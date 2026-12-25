#if LAA_BUILD
import LAAKit
import SwiftUI

/// Modular state boundary for Today › Routine (`fup_9c805b96bd0e`, `fup_25551c3e4e4e`):
/// tag-based fixed routines (`平日`, `休日`, `祝日`, plus custom user tags) rendered on the
/// exact Schedule `D` 24-hour time-axis timeline with live `Now` indicator.
@MainActor final class LAATodayRoutineStore: ObservableObject {
    @Published private(set) var items: [LAAOwnerRoutineItem] = []
    @Published private(set) var tags: [LAAOwnerRoutineTag] = LAAOwnerRoutineTag.defaultTags
    @Published private(set) var activeTagID: String = LAAOwnerRoutineTag.weekdayID
    @Published private(set) var checkedIDs: Set<String> = []
    @Published private(set) var scheduleLabel: String = "平日"
    @Published private(set) var rest: LAAOwnerRoutineRest?
    @Published private(set) var isLoading = false
    @Published private(set) var isMutating = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var loadedTagGeneration = 0

    @Published var filter: LAATodayRoutineFilter = .active

    static let cacheTTL: TimeInterval = 60

    private let todayProvider: () -> Date
    private var loadsStarted = 0
    private var tagRefreshTask: Task<Void, Never>?
    private var cacheKey: String?
    private var tagSnapshots: [String: LAAOwnerRoutineTagSnapshot] = [:]
    private var tagFetchedAt: [String: Date] = [:]
    private var tagFetchedDate: [String: String] = [:]
    private var tagFetchedRevision: [String: Int] = [:]

    var canCreate: Bool { true }

    nonisolated static func shouldApplyLoadResponse(
        loadID: Int,
        latestLoadID: Int,
        requestedTagID: String,
        currentTagID: String,
        isCancelled: Bool
    ) -> Bool {
        !isCancelled && loadID == latestLoadID && requestedTagID == currentTagID
    }

    nonisolated static func shouldFetch(
        hasSnapshot: Bool,
        fetchedAt: Date?,
        fetchedDate: String?,
        todayISO: String,
        fetchedRevision: Int?,
        bridgeRevision: Int,
        force: Bool,
        now: Date = Date(),
        ttl: TimeInterval = cacheTTL
    ) -> Bool {
        if force || !hasSnapshot { return true }
        guard let fetchedAt, fetchedDate == todayISO, fetchedRevision == bridgeRevision else { return true }
        let elapsed = now.timeIntervalSince(fetchedAt)
        return elapsed < 0 || !(elapsed < ttl)
    }

    private func recordCurrentTagSnapshot() {
        let snapshot = LAAOwnerRoutineTagSnapshot(
            items: items,
            scheduleLabel: scheduleLabel,
            rest: rest,
            checkedDate: todayISO,
            checkedIDs: Array(checkedIDs)
        )
        tagSnapshots[activeTagID] = snapshot
        saveLocal()
    }

    private func updateActiveTagItemCount() {
        guard let idx = tags.firstIndex(where: { $0.id == activeTagID }) else { return }
        let existing = tags[idx]
        if existing.itemCount != items.count {
            tags[idx] = LAAOwnerRoutineTag(
                id: existing.id,
                name: existing.name,
                builtIn: existing.builtIn,
                itemCount: items.count
            )
        }
    }

    private func saveLocal() {
        guard let cacheKey else { return }
        LAAGoogleCache.save(
            LAAOwnerRoutineLocalState(
                activeTagID: activeTagID,
                tags: tags,
                snapshotsByTag: tagSnapshots
            ),
            key: cacheKey
        )
    }

    init(todayProvider: @escaping () -> Date = { LAATodayClock.now() }) {
        self.todayProvider = todayProvider
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-laa-today-routine-filter"),
           args.indices.contains(idx + 1),
           let parsed = LAATodayRoutineFilter(rawValue: args[idx + 1]) {
            filter = parsed
        }
        #endif
    }

    var todayISO: String {
        LAATodayRoutineEngine.isoDate(todayProvider())
    }

    var activeTag: LAAOwnerRoutineTag? {
        tags.first { $0.id == activeTagID }
    }

    var visibleItems: [LAAOwnerRoutineItem] {
        LAATodayRoutineEngine.filtered(items, by: filter)
    }

    var timelinePlan: LAATodayRoutineTimelinePlan {
        LAATodayRoutineEngine.timelinePlan(items: visibleItems)
    }

    var progress: LAAOwnerRoutineProgress {
        LAATodayRoutineEngine.progress(items: items, checkedIDs: checkedIDs)
    }

    private func encodedTagQuery() -> String {
        let encoded = activeTagID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? activeTagID
        return "tag=\(encoded)"
    }

    private func applyResponse(_ response: LAAOwnerRoutineListResponse) {
        items = response.items
        checkedIDs = Set(response.checkedIds)
        if let incomingTags = response.tags, !incomingTags.isEmpty {
            tags = incomingTags
            let validIDs = Set(incomingTags.map(\.id))
            tagSnapshots = tagSnapshots.filter { validIDs.contains($0.key) }
            tagFetchedAt = tagFetchedAt.filter { validIDs.contains($0.key) }
            tagFetchedDate = tagFetchedDate.filter { validIDs.contains($0.key) }
            tagFetchedRevision = tagFetchedRevision.filter { validIDs.contains($0.key) }
        }
        if let active = response.activeTagId, !active.isEmpty {
            activeTagID = active
        }
        if let label = response.scheduleLabel, !label.isEmpty {
            scheduleLabel = label
        } else if let current = tags.first(where: { $0.id == activeTagID }) {
            scheduleLabel = current.name
        }
        rest = response.rest
        loadedTagGeneration &+= 1
        recordCurrentTagSnapshot()
    }

    func selectTag(_ tagID: String, bridge: LAABridgeSession) {
        guard tagID != activeTagID else { return }
        activeTagID = tagID
        if let cached = tagSnapshots[tagID] {
            items = cached.items
            scheduleLabel = cached.scheduleLabel
            rest = cached.rest
            checkedIDs = cached.checkedDate == todayISO ? Set(cached.checkedIDs) : []
            loadedTagGeneration &+= 1
        } else {
            items = []
            rest = nil
            if let current = tags.first(where: { $0.id == tagID }) {
                scheduleLabel = current.name
            }
        }
        saveLocal()
        tagRefreshTask?.cancel()
        tagRefreshTask = Task { [weak self] in
            await self?.refresh(bridge: bridge)
        }
    }

    func refresh(bridge: LAABridgeSession, force: Bool = false, now: Date = Date()) async {
        guard bridge.status == .paired, let deviceID = bridge.deviceID else {
            errorMessage = nil
            return
        }
        let identity = deviceID + ":owner-routines"
        if cacheKey != identity {
            cacheKey = identity
            tagFetchedAt = [:]
            tagFetchedDate = [:]
            tagFetchedRevision = [:]
            if let cached = LAAGoogleCache.read(LAAOwnerRoutineLocalState.self, key: identity) {
                if !cached.tags.isEmpty { tags = cached.tags }
                tagSnapshots = cached.snapshotsByTag
                if let snapshot = cached.snapshotsByTag[activeTagID] {
                    items = snapshot.items
                    scheduleLabel = snapshot.scheduleLabel
                    rest = snapshot.rest
                    checkedIDs = snapshot.checkedDate == todayISO ? Set(snapshot.checkedIDs) : []
                    loadedTagGeneration &+= 1
                }
            }
        }
        let requestedTagID = activeTagID
        let today = todayISO
        if errorMessage == nil,
           !Self.shouldFetch(
               hasSnapshot: tagSnapshots[requestedTagID] != nil,
               fetchedAt: tagFetchedAt[requestedTagID],
               fetchedDate: tagFetchedDate[requestedTagID],
               todayISO: today,
               fetchedRevision: tagFetchedRevision[requestedTagID],
               bridgeRevision: bridge.revision,
               force: force,
               now: now
           ) {
            return
        }
        loadsStarted += 1
        let start = loadsStarted
        isLoading = true
        errorMessage = nil
        defer {
            if start == loadsStarted { isLoading = false }
        }
        do {
            let path = "/v1/owner-routines?date=\(today)&\(encodedTagQuery())"
            let response: LAAOwnerRoutineListResponse = try await bridge.read(path)
            guard Self.shouldApplyLoadResponse(
                loadID: start,
                latestLoadID: loadsStarted,
                requestedTagID: requestedTagID,
                currentTagID: activeTagID,
                isCancelled: Task.isCancelled
            ) else { return }
            let resolvedTagID = response.activeTagId ?? requestedTagID
            tagFetchedAt[resolvedTagID] = now
            tagFetchedDate[resolvedTagID] = today
            tagFetchedRevision[resolvedTagID] = bridge.revision
            applyResponse(response)
        } catch is CancellationError {
            return
        } catch {
            guard Self.shouldApplyLoadResponse(
                loadID: start,
                latestLoadID: loadsStarted,
                requestedTagID: requestedTagID,
                currentTagID: activeTagID,
                isCancelled: Task.isCancelled
            ) else { return }
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "ルーティンを読み込めませんでした。"
        }
    }

    func createTag(name: String, copyFromTagID: String?, bridge: LAABridgeSession) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let body = try JSONEncoder().encode(LAAOwnerRoutineTagCreatePayload(name: trimmed, copyFromTagId: copyFromTagID))
            let result: LAABridgeResponse<LAAOwnerRoutineListResponse> = try await bridge.request(
                method: "POST",
                path: "/v1/owner-routines/tags",
                jsonBody: body
            )
            applyResponse(result.data)
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "タグを作成できませんでした。"
            return false
        }
    }

    func renameTag(tagID: String, name: String, bridge: LAABridgeSession) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let body = try JSONEncoder().encode(LAAOwnerRoutineTagPatchPayload(name: trimmed))
            let encoded = tagID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tagID
            let result: LAABridgeResponse<LAAOwnerRoutineListResponse> = try await bridge.request(
                method: "PATCH",
                path: "/v1/owner-routines/tags/\(encoded)",
                jsonBody: body
            )
            applyResponse(result.data)
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "タグ名を変更できませんでした。"
            return false
        }
    }

    func deleteTag(tagID: String, bridge: LAABridgeSession) async -> Bool {
        guard tagID != LAAOwnerRoutineTag.weekdayID, bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let encoded = tagID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tagID
            let result: LAABridgeResponse<LAAOwnerRoutineListResponse> = try await bridge.request(
                method: "DELETE",
                path: "/v1/owner-routines/tags/\(encoded)"
            )
            applyResponse(result.data)
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "タグを削除できませんでした。"
            return false
        }
    }

    func toggleCheck(id: String, bridge: LAABridgeSession) async {
        guard bridge.status == .paired else { return }
        let nextDone = !checkedIDs.contains(id)
        if nextDone { checkedIDs.insert(id) } else { checkedIDs.remove(id) }
        do {
            let body = try JSONEncoder().encode(LAAOwnerRoutineCheckPayload(done: nextDone, tagId: activeTagID))
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let response: LAABridgeResponse<LAAOwnerRoutineListResponse> = try await bridge.request(
                method: "PUT",
                path: "/v1/owner-routines/\(encoded)/check/\(todayISO)?\(encodedTagQuery())",
                jsonBody: body
            )
            checkedIDs = Set(response.data.checkedIds)
            recordCurrentTagSnapshot()
        } catch {
            if nextDone { checkedIDs.remove(id) } else { checkedIDs.insert(id) }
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
            let scoped = LAAOwnerRoutineCreatePayload(
                period: payload.period,
                time: payload.time,
                name: payload.name,
                action: payload.action,
                firstStep: payload.firstStep,
                goalId: payload.goalId,
                status: payload.status,
                durationMinutes: payload.durationMinutes,
                tagId: activeTagID
            )
            let body = try JSONEncoder().encode(scoped)
            let result: LAABridgeResponse<LAAOwnerRoutineItem> = try await bridge.request(
                method: "POST",
                path: "/v1/owner-routines?\(encodedTagQuery())",
                jsonBody: body
            )
            items.append(result.data)
            updateActiveTagItemCount()
            recordCurrentTagSnapshot()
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
            var scoped = payload
            scoped.tagId = activeTagID
            let body = try JSONEncoder().encode(scoped)
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let result: LAABridgeResponse<LAAOwnerRoutineItem> = try await bridge.request(
                method: "PATCH",
                path: "/v1/owner-routines/\(encoded)?\(encodedTagQuery())",
                jsonBody: body
            )
            if let idx = items.firstIndex(where: { $0.id == id }) {
                items[idx] = result.data
            }
            recordCurrentTagSnapshot()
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
                path: "/v1/owner-routines/\(encoded)?\(encodedTagQuery())"
            )
            items.removeAll { $0.id == id }
            checkedIDs.remove(id)
            updateActiveTagItemCount()
            recordCurrentTagSnapshot()
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "ルーティンを削除できませんでした。"
            return false
        }
    }

    func reset() {
        tagRefreshTask?.cancel()
        tagRefreshTask = nil
        loadsStarted += 1
        cacheKey = nil
        tagSnapshots = [:]
        tagFetchedAt = [:]
        tagFetchedDate = [:]
        tagFetchedRevision = [:]
        items = []
        checkedIDs = []
        isLoading = false
        isMutating = false
        errorMessage = nil
    }

    #if DEBUG
    func setForTesting(tags: [LAAOwnerRoutineTag], activeTagID: String, items: [LAAOwnerRoutineItem], checkedIDs: Set<String> = []) {
        self.tags = tags
        self.activeTagID = activeTagID
        self.items = items
        self.checkedIDs = checkedIDs
        self.scheduleLabel = tags.first(where: { $0.id == activeTagID })?.name ?? "平日"
    }
    #endif
}

// MARK: - Today › Routine Main View (Schedule 'D' Timeline + Tag-Based Fixed Routines)

enum LAATodayRoutineAccessibility {
    static func countLabel(_ count: Int, language: AppLanguage = AppLanguage.current) -> String {
        AppLocalization.string("\(count) routines", language: language)
    }
}

struct LAATodayRoutineView: View {
    @ObservedObject var store: LAATodayRoutineStore
    let createID: Int
    let onCreateConsumed: () -> Void
    let onConnect: () -> Void

    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ScaledMetric(relativeTo: .footnote) private var scaledMinBlockHeight: CGFloat = 44
    @Namespace private var tagHighlight

    @State private var showCreateSheet = false
    @State private var editingItem: LAAOwnerRoutineItem?
    @State private var inspectedItem: LAAOwnerRoutineItem?
    @State private var desktopSelectedID: String?
    @State private var userClearedSelection = false
    @FocusState private var listFocused: Bool
    @State private var showNewTagSheet = false
    @State private var renamingTag: LAAOwnerRoutineTag?
    @State private var measuredWidth: CGFloat = 0
    @State private var addTagFeedback = 0

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    nonisolated static func flexibleScrollID(_ id: String) -> String {
        "laa.today.routine.flexible.\(id)"
    }

    nonisolated static func navigableRoutineIDs(timedIDs: [String], flexibleIDs: [String]) -> [String] {
        LAATodaySubtabDesktopSelection.deduplicated(timedIDs + flexibleIDs)
    }

    nonisolated static func shouldTickTimeline(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool = true
    ) -> Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive
        )
    }

    /// Menu bar commands for Plan › Routine on Mac: an open editor sheet, an
    /// in-flight load, or a read-only/unpaired payload must not leave ⌘⇧N or
    /// ⌘R acting behind it.
    nonisolated static func macCommands(
        paired: Bool,
        canCreate: Bool,
        loading: Bool,
        modalPresented: Bool = false,
        create: @escaping () -> Void,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: LAACopy.Today.addRoutine,
            newShortcut: "n",
            newModifiers: [.command, .shift],
            canCreate: paired && canCreate && !loading && !modalPresented,
            create: create,
            canReload: paired && !loading && !modalPresented,
            reload: reload
        )
    }

    var body: some View {
        let metrics = LAATodayTimelineMetrics(desktop: desktop, scaledMinBlockHeight: scaledMinBlockHeight)
        let canvasW = metrics.canvasWidth(for: measuredWidth)
        let plan = LAATodayRoutineEngine.timelinePlan(
            items: store.visibleItems,
            maxColumns: metrics.maxColumns,
            canvasWidth: Double(canvasW),
            minBlockHeight: Double(metrics.minBlockHeight),
            minBlockWidth: Double(metrics.minBlockWidth),
            basePointsPerHour: Double(metrics.basePointsPerHour),
            columnGap: Double(metrics.columnGap),
            rowGap: Double(metrics.rowGap),
            blockVerticalInset: Double(metrics.blockVerticalInset),
            topInset: Double(metrics.topInset),
            bottomInset: Double(metrics.bottomInset)
        )
        let navigableIDs = Self.navigableRoutineIDs(
            timedIDs: plan.timed.map(\.id),
            flexibleIDs: plan.flexible.map(\.id)
        )
        let availableIDs = store.visibleItems.map(\.id)

        Group {
            if desktop {
                GeometryReader { proxy in
                    let primaryWidth = LAATodayDesktopView.timelineColumnWidth(available: proxy.size.width)
                    HStack(spacing: 0) {
                        routineTimelinePane(plan: plan, metrics: metrics, canvasW: canvasW)
                            .padding(.horizontal, LAASpacing.horizontal)
                            .padding(.top, LAASpace.s4)
                            .frame(width: primaryWidth)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                            .background(LAAColor.background)
                            .accessibilityIdentifier("laa.today.routine.desktop.list")
                            .focusable()
                            .focusEffectDisabled()
                            .focused($listFocused)
                            .onAppear { listFocused = true }
                            .onKeyPress(.upArrow) {
                                stepDesktopSelection(by: -1, navigableIDs: navigableIDs)
                            }
                            .onKeyPress(.downArrow) {
                                stepDesktopSelection(by: 1, navigableIDs: navigableIDs)
                            }
                            .onKeyPress(.return) {
                                guard let next = LAATodaySubtabDesktopSelection.returnSelection(
                                    current: desktopSelectedID,
                                    navigableIDs: navigableIDs
                                ) else { return .ignored }
                                userClearedSelection = false
                                desktopSelectedID = next
                                return .handled
                            }
                            .laaMacSectionCommands(Self.macCommands(
                                paired: bridge.status == .paired,
                                canCreate: store.canCreate,
                                loading: store.isLoading,
                                modalPresented: showCreateSheet || editingItem != nil || showNewTagSheet || renamingTag != nil,
                                create: { showCreateSheet = true },
                                reload: { Task { await store.refresh(bridge: bridge, force: true) } }
                            ))

                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(width: LAAStroke.rule)
                            .accessibilityHidden(true)

                        desktopDetailPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(LAAColor.background)
                    }
                }
                .onKeyPress(.escape) {
                    guard desktopSelectedID != nil else { return .ignored }
                    userClearedSelection = true
                    desktopSelectedID = nil
                    return .handled
                }
            } else {
                routineTimelinePane(plan: plan, metrics: metrics, canvasW: canvasW)
            }
        }
        .onAppear {
            #if DEBUG
            if desktopSelectedID == nil {
                let args = ProcessInfo.processInfo.arguments
                if let idx = args.firstIndex(of: "-laa-today-selected"), args.indices.contains(idx + 1) {
                    userClearedSelection = false
                    desktopSelectedID = args[idx + 1]
                }
            }
            #endif
        }
        .onChange(of: navigableIDs, initial: true) { _, ids in
            guard desktop else { return }
            let reconciled = LAATodaySubtabDesktopSelection.reconcile(
                current: desktopSelectedID,
                availableIDs: availableIDs,
                navigableIDs: ids,
                userCleared: userClearedSelection
            )
            if desktopSelectedID != reconciled {
                desktopSelectedID = reconciled
            }
        }
        .onChange(of: createID) { _, value in
            guard value > 0 else { return }
            onCreateConsumed()
            showCreateSheet = true
        }
        .sheet(isPresented: $showCreateSheet) {
            LAATodayRoutineEditorSheet(
                existing: nil,
                activeTagName: store.activeTag?.name ?? store.scheduleLabel,
                isWeekdayCanonical: store.activeTagID == LAAOwnerRoutineTag.weekdayID
            ) { payload in
                await store.createItem(payload, bridge: bridge)
            } onPatch: { _, _ in
                false
            }
            .laaSheetSize(.form)
        }
        .sheet(item: $editingItem) { item in
            LAATodayRoutineEditorSheet(
                existing: item,
                activeTagName: store.activeTag?.name ?? store.scheduleLabel,
                isWeekdayCanonical: store.activeTagID == LAAOwnerRoutineTag.weekdayID
            ) { _ in
                false
            } onPatch: { id, patch in
                await store.updateItem(id: id, payload: patch, bridge: bridge)
            }
            .laaSheetSize(.form)
        }
        .laaPhoneDetail(desktop: desktop, item: $inspectedItem) { item in
            LAATodayRoutineDetailSheet(
                item: item,
                tagName: store.activeTag?.name ?? store.scheduleLabel,
                isWeekdayCanonical: store.activeTagID == LAAOwnerRoutineTag.weekdayID,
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
        .sheet(isPresented: $showNewTagSheet) {
            LAATodayRoutineTagSheet(
                mode: .create,
                availableTags: store.tags,
                defaultCopySourceID: store.activeTagID
            ) { name, copyFrom in
                await store.createTag(name: name, copyFromTagID: copyFrom, bridge: bridge)
            }
            .laaSheetSize(.form)
        }
        .sheet(item: $renamingTag) { tag in
            LAATodayRoutineTagSheet(
                mode: .rename(tag),
                availableTags: store.tags,
                defaultCopySourceID: nil
            ) { name, _ in
                await store.renameTag(tagID: tag.id, name: name, bridge: bridge)
            }
            .laaSheetSize(.form)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.routine.root")
    }

    private func stepDesktopSelection(by delta: Int, navigableIDs: [String]) -> KeyPress.Result {
        guard let next = LAATodaySubtabDesktopSelection.step(
            current: desktopSelectedID,
            navigableIDs: navigableIDs,
            delta: delta
        ) else { return .ignored }
        userClearedSelection = false
        desktopSelectedID = next
        return .handled
    }

    // MARK: - Tag Header + Schedule-'D' Vertical Timeline Pane

    private func routineTimelinePane(
        plan: LAATodayRoutineTimelinePlan,
        metrics: LAATodayTimelineMetrics,
        canvasW: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            if bridge.status != .paired {
                pairingBanner
            }

            if let error = store.errorMessage {
                Text(verbatim: error)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityIdentifier("laa.today.routine.error")
            }

            tagHeaderCard

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        if store.isLoading && store.items.isEmpty {
                            LAALoadingDots()
                                .padding(.vertical, LAASpace.s8)
                        } else if plan.flexible.isEmpty && plan.timed.isEmpty {
                            emptyBanner
                        }
                        timelineGrid(plan: plan, metrics: metrics, canvasWidth: canvasW)
                        if !plan.flexible.isEmpty {
                            flexibleStrip(plan.flexible, metrics: metrics)
                        }
                    }
                    .padding(.bottom, LAASpace.s16)
                }
                .scrollIndicators(desktop ? .automatic : .hidden)
                .onAppear {
                    let target = LAATodayRoutineEngine.defaultScrollHour(items: store.visibleItems, now: LAATodayClock.now())
                    proxy.scrollTo("routine-hour-\(target)", anchor: .top)
                }
                .onChange(of: plan.timed.isEmpty) { wasEmpty, isEmpty in
                    if wasEmpty && !isEmpty {
                        let target = LAATodayRoutineEngine.defaultScrollHour(items: store.visibleItems, now: LAATodayClock.now())
                        proxy.scrollTo("routine-hour-\(target)", anchor: .top)
                    }
                }
                .onChange(of: store.loadedTagGeneration) { _, _ in
                    let target = LAATodayRoutineEngine.defaultScrollHour(items: store.visibleItems, now: LAATodayClock.now())
                    proxy.scrollTo("routine-hour-\(target)", anchor: .top)
                }
                .onChange(of: desktopSelectedID) { _, id in
                    guard desktop, let id else { return }
                    if let timed = plan.timed.first(where: { $0.id == id }) {
                        let hour = max(0, min(23, Int(timed.startMinutes / 60)))
                        withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) {
                            proxy.scrollTo("routine-hour-\(hour)", anchor: .center)
                        }
                    } else if plan.flexible.contains(where: { $0.id == id }) {
                        withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) {
                            proxy.scrollTo(Self.flexibleScrollID(id))
                        }
                    }
                }
            }
        }
        // Take the width offered, never the grid's own: the grid is drawn from this measure, and would keep
        // its first guess (a 440 pt phone's) on every narrower one.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(measuredWidth - width) > 0.5 { measuredWidth = width }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var pairingBanner: some View {
        HStack(spacing: LAASpace.s12) {
            Text(verbatim: "Macへ接続するとルーティンと同期します。")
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

    private var tagHeaderCard: some View {
        let prog = store.progress
        let today = LAATodayClock.now()
        let scale: CGFloat = desktop ? LAAType.platformScale : 1
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8 * scale) {
                    Text(verbatim: LAATodayTimelineMetrics.compactDateTitle(today))
                        .laaTextStyle(.body)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: LAATodayTimelineMetrics.compactWeekdayTitle(today, language: appLanguage.selection))
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                }

                Spacer(minLength: LAASpace.s8)

                Text(verbatim: store.activeTag?.name ?? store.scheduleLabel)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)

                if prog.total > 0 {
                    Text(verbatim: LAATodayRoutineAccessibility.countLabel(prog.total, language: appLanguage.selection))
                        .laaTextStyle(.secondary)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.today.routine.progress")
                }

                LAAChromeIconMenu(icon: .more, label: LAACopy.Today.editTag, identifier: "laa.today.routine.tagMenu") {
                    ForEach(LAATodayRoutineFilter.allCases) { option in
                        Button {
                            store.filter = option
                        } label: {
                            if store.filter == option {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(verbatim: option.title)
                            }
                        }
                    }
                    if let active = store.activeTag {
                        Divider()
                        Button {
                            renamingTag = active
                        } label: {
                            Label { Text(verbatim: LAACopy.Today.renameTag) } icon: { LAASymbol("pencil") }
                        }
                        if active.id != LAAOwnerRoutineTag.weekdayID {
                            Button(role: .destructive) {
                                Task { _ = await store.deleteTag(tagID: active.id, bridge: bridge) }
                            } label: {
                                Label(LAACopy.Today.deleteTag, systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 32 * scale)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LAASpace.s8) {
                    ForEach(store.tags) { tag in
                        tagChip(tag)
                    }
                    Button {
                        addTagFeedback &+= 1
                        showNewTagSheet = true
                    } label: {
                        HStack(spacing: LAASpace.s4) {
                            LAAIconImage(.new, size: 12 * scale)
                            Text(verbatim: LAACopy.Today.addTag)
                                .laaTextStyle(.note)
                                .fontWeight(.medium)
                        }
                        .foregroundStyle(LAAColor.secondaryText)
                        .padding(.horizontal, LAASpace.s12)
                        .frame(height: desktop ? 26 * scale : 28)
                        .overlay {
                            RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                        }
                        .frame(minHeight: desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(LAATactilePressButtonStyle())
                    .sensoryFeedback(.selection, trigger: addTagFeedback)
                    .accessibilityIdentifier("laa.today.routine.tag.add")
                }
                .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: store.activeTagID)
                .sensoryFeedback(.selection, trigger: store.activeTagID)
            }

            if !store.items.isEmpty {
                LAATodayRuledMetricsRow(
                    metrics: LAATodayExecutionFlowModel.routineMetrics(
                        items: store.items,
                        checkedIDs: store.checkedIDs,
                        now: today
                    ),
                    identifier: "laa.today.routine.metrics"
                ) { metric in
                    guard let id = metric.targetID,
                          let matched = store.items.first(where: { $0.id == id }) else { return }
                    if desktop {
                        userClearedSelection = false
                        desktopSelectedID = matched.id
                    } else {
                        inspectedItem = matched
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.routine.tagBar")
    }

    private func tagChip(_ tag: LAAOwnerRoutineTag) -> some View {
        let selected = store.activeTagID == tag.id
        let scale: CGFloat = desktop ? LAAType.platformScale : 1
        let chipShape = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        return Button {
            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                store.selectTag(tag.id, bridge: bridge)
            }
        } label: {
            Text(verbatim: tag.name)
                .laaTextStyle(.secondary)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? LAAColor.link : LAAColor.secondaryText)
                .padding(.horizontal, LAASpace.s12)
                .frame(height: desktop ? 26 * scale : 28)
                .background {
                    if selected {
                        if reduceMotion {
                            chipShape.fill(LAAColor.selectionFill)
                        } else {
                            chipShape
                                .fill(LAAColor.selectionFill)
                                .matchedGeometryEffect(id: "routine.tag.selected", in: tagHighlight)
                        }
                    }
                }
                .overlay {
                    if !selected {
                        chipShape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                    }
                }
                .frame(minHeight: desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea)
                .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .contextMenu {
            Button {
                renamingTag = tag
            } label: {
                Label(LAACopy.Today.renameTag, systemImage: "pencil")
            }
            if tag.id != LAAOwnerRoutineTag.weekdayID {
                Button(role: .destructive) {
                    Task { _ = await store.deleteTag(tagID: tag.id, bridge: bridge) }
                } label: {
                    Label(LAACopy.Today.deleteTag, systemImage: "trash")
                }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("laa.today.routine.tag.\(tag.id)")
    }

    // MARK: - Anytime (Untimed) Strip — SPEC.md section C (after the end of the time axis)

    private func flexibleStrip(_ items: [LAAOwnerRoutineItem], metrics: LAATodayTimelineMetrics) -> some View {
        let scale = metrics.platformScale
        return VStack(alignment: .leading, spacing: LAASpace.s8 * scale) {
            Text(verbatim: LAACopy.Today.flexible.uppercased())
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .tracking(LAAType.canvas.label * 0.11 * scale)
                .foregroundStyle(LAAColor.secondaryText)
                .padding(.bottom, LAASpace.s4 * scale)
                .frame(maxWidth: .infinity, alignment: .leading)

            ForEach(items) { item in
                anytimeRow(item, metrics: metrics)
                    .id(Self.flexibleScrollID(item.id))
            }
        }
        .padding(.top, LAASpace.s12 * scale)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.routine.flexible")
    }

    private func anytimeRow(_ item: LAAOwnerRoutineItem, metrics: LAATodayTimelineMetrics) -> some View {
        let scale = metrics.platformScale
        let status = item.parsedStatus
        let isSelected = desktop && desktopSelectedID == item.id
        let blockPalette = LAATodayCalendarPalette.routinePalette(for: item.period, palette: palette)
        let barColor: Color = status == .paused ? LAAColor.separator : blockPalette.bar
        let isGoalLinked = !(item.goalId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let mutedTitle = status == .paused
        let cardShape = RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)

        return Button {
            if desktop {
                userClearedSelection = false
                desktopSelectedID = item.id
            } else {
                inspectedItem = item
            }
        } label: {
            HStack(alignment: .center, spacing: LAASpace.s12 * scale) {
                if status == .draft {
                    Canvas { context, size in
                        var path = Path()
                        let x = metrics.leftBarWidth / 2
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(path, with: .color(barColor),
                                       style: StrokeStyle(lineWidth: metrics.leftBarWidth, dash: [4 * scale, 3 * scale]))
                    }
                    .frame(width: metrics.leftBarWidth, height: 22 * scale)
                    .accessibilityHidden(true)
                } else {
                    Rectangle()
                        .fill(barColor)
                        .frame(width: metrics.leftBarWidth, height: 22 * scale)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 2 * scale) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8 * scale) {
                        Text(verbatim: item.name)
                            .laaTextStyle(.secondary)
                            .fontWeight(mutedTitle ? .regular : .medium)
                            .foregroundStyle(isSelected ? LAAColor.link : (mutedTitle ? LAAColor.secondaryText : LAAColor.text))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: item.period)
                            .laaTextStyle(.note)
                            .fontWeight(.regular)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1)
                        if status == .paused {
                            LAAIconImage(.pause, size: LAAIconSize.inline * scale)
                                .foregroundStyle(LAAColor.secondaryText)
                                .accessibilityHidden(true)
                        }
                        if isGoalLinked {
                            LAAIconImage(.link, size: LAAIconSize.inline * scale)
                                .foregroundStyle(LAAColor.secondaryText)
                                .accessibilityLabel(Text(verbatim: "Goal"))
                        }
                        if status == .draft || status == .paused {
                            Text(verbatim: status.title)
                                .laaTextStyle(.note)
                                .fontWeight(.regular)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    if !item.action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(verbatim: item.action)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, LAASpace.s12 * scale)
            .padding(.vertical, LAASpace.s12 * scale)
            .frame(maxWidth: .infinity, minHeight: 48 * scale, alignment: .leading)
            .background {
                cardShape.fill(isSelected ? LAAColor.selectionFill : (status == .paused ? blockPalette.recededTint : blockPalette.tint))
            }
            .overlay(
                cardShape.strokeBorder(isSelected ? LAAColor.link.opacity(0.45) : blockPalette.border, lineWidth: LAAStroke.rule)
            )
            .contentShape(cardShape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("laa.today.routine.item.\(item.id)")
    }

    // MARK: - SPEC.md D 24-Hour Vertical Timeline Grid + Live 'Now' Line

    @ViewBuilder
    private func timelineGrid(plan: LAATodayRoutineTimelinePlan, metrics: LAATodayTimelineMetrics, canvasWidth: CGFloat) -> some View {
        if Self.shouldTickTimeline(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: desktop,
            tabActive: tabActive
        ) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                timelineGridCanvas(
                    plan: plan,
                    metrics: metrics,
                    canvasWidth: canvasWidth,
                    nowDate: LAATodayClock.now(fallback: context.date)
                )
            }
        } else {
            timelineGridCanvas(
                plan: plan,
                metrics: metrics,
                canvasWidth: canvasWidth,
                nowDate: LAATodayClock.now()
            )
        }
    }

    private func timelineGridCanvas(
        plan: LAATodayRoutineTimelinePlan,
        metrics: LAATodayTimelineMetrics,
        canvasWidth: CGFloat,
        nowDate: Date
    ) -> some View {
        let nowMins = LAATodayRoutineEngine.nowMinutes(now: nowDate)

        return ZStack(alignment: .topLeading) {
            LAATodayTimelineScrollAnchors(scale: plan.scale, prefix: "routine-hour-")

            LAATodayTimelineAxisLayer(
                scale: plan.scale,
                metrics: metrics,
                canvasWidth: canvasWidth,
                nowMinutes: nowMins
            )

            ForEach(plan.timed) { placed in
                let hFrame = placed.horizontalFrame(canvasWidth: Double(canvasWidth), columnGap: Double(metrics.columnGap))
                let blockWidth = CGFloat(hFrame.width)
                let blockHeight = CGFloat(placed.height)
                timelineRoutineBlock(
                    placed,
                    blockWidth: blockWidth,
                    blockHeight: blockHeight,
                    nowMinutes: nowMins,
                    metrics: metrics
                )
                .offset(x: metrics.canvasOriginX + CGFloat(hFrame.x), y: CGFloat(placed.y))
            }

            LAATodayTimelineNowOverlay(
                scale: plan.scale,
                metrics: metrics,
                nowMinutes: nowMins
            )
        }
        .frame(width: metrics.canvasOriginX + canvasWidth, height: CGFloat(plan.scale.totalHeight), alignment: .topLeading)
        .accessibilityIdentifier("laa.today.routine.timeline")
    }

    private func timelineRoutineBlock(
        _ placed: LAATodayRoutinePlacedBlock,
        blockWidth: CGFloat,
        blockHeight: CGFloat,
        nowMinutes: Double,
        metrics: LAATodayTimelineMetrics
    ) -> some View {
        let item = placed.item
        let status = item.parsedStatus
        let isSelected = desktop && desktopSelectedID == item.id
        let isGoalLinked = !(item.goalId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let blockPalette = LAATodayCalendarPalette.routinePalette(for: item.period, palette: palette)
        // Checkboxes removed from Plan › Routine (owner, 2026-12-07).
        let blockState = routineBlockState(placed: placed, status: status, checked: false, nowMinutes: nowMinutes)

        return LAATodayTimelineBlockView(
            title: item.name,
            categoryName: item.period,
            timeRange: placed.timeRangeLabel,
            blockPalette: blockPalette,
            state: blockState,
            isSelected: isSelected,
            isGoalLinked: isGoalLinked,
            hasCheckSlot: false,
            blockWidth: blockWidth,
            blockHeight: blockHeight,
            metrics: metrics,
            accessibilityIdentifier: "laa.today.routine.item.\(item.id)",
            onSelect: {
                if desktop {
                    userClearedSelection = false
                    desktopSelectedID = item.id
                } else {
                    inspectedItem = item
                }
            }
        )
        .frame(width: blockWidth, height: blockHeight, alignment: .topLeading)
    }

    private func routineBlockState(
        placed: LAATodayRoutinePlacedBlock,
        status: LAAOwnerRoutineStatus,
        checked: Bool,
        nowMinutes: Double
    ) -> LAATodayTimelineBlockState {
        switch status {
        case .draft: return .draft
        case .paused: return .paused
        case .adopted:
            if checked { return .done }
            if !(nowMinutes < placed.startMinutes) && nowMinutes < placed.endMinutes {
                return .current
            }
            return .normal
        }
    }

    private var emptyBanner: some View {
        HStack(spacing: LAASpace.s12) {
            Text(verbatim: "このタグの固定ルーティンはまだありません。")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: LAASpace.s8)
            Button {
                showCreateSheet = true
            } label: {
                Text(verbatim: LAACopy.Today.add)
                    .laaTextStyle(.secondary)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.link)
                    .laaControlHitTarget()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.today.routine.emptyAdd")
        }
        .padding(.bottom, LAASpace.s8)
    }

    // MARK: - Desktop Detail Column

    @ViewBuilder
    private var desktopDetailPane: some View {
        let current = desktopSelectedID.flatMap { id in store.items.first { $0.id == id } }
        if let item = current {
            ScrollView(.vertical) {
                LAATodayRoutineDetailContent(
                    item: item,
                    tagName: store.activeTag?.name ?? store.scheduleLabel,
                    isWeekdayCanonical: store.activeTagID == LAAOwnerRoutineTag.weekdayID,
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
                            if ok {
                                userClearedSelection = false
                                desktopSelectedID = nil
                            }
                        }
                    }
                )
                .frame(maxWidth: LAADesktopMetrics.documentWidth, alignment: .leading)
                .padding(LAASpace.s24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .id(item.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background)
        } else {
            LAAMacEmptyDetail(
                symbol: "repeat",
                title: LAACopy.Today.sectionRoutine,
                message: "左のタイムラインからルーティンを選ぶと詳細と編集項目を表示します。"
            )
            .background(LAAColor.background)
        }
    }
}

// MARK: - Routine Detail Sheet & Content

private struct LAATodayRoutineDetailSheet: View {
    let item: LAAOwnerRoutineItem
    let tagName: String
    let isWeekdayCanonical: Bool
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
                    tagName: tagName,
                    isWeekdayCanonical: isWeekdayCanonical,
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
            .scrollIndicators(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: item.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(LAACopy.Today.done)) { dismiss() }
                        .accessibilityIdentifier("laa.today.routine.detail.done")
                }
            }
        }
    }
}

private struct LAATodayRoutineDetailContent: View {
    @Environment(\.laaDesktop) private var desktop
    let item: LAAOwnerRoutineItem
    let tagName: String
    let isWeekdayCanonical: Bool
    let isChecked: Bool
    let onToggleCheck: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(\.laaPalette) private var palette
    @State private var confirmDelete = false

    private var formattedTimeRange: String {
        guard let parsed = LAATodayRoutineEngine.parseTime(item.time) else {
            return LAACopy.Today.flexible
        }
        let start = parsed.hour * 60 + parsed.minute
        let duration = item.durationMinutes ?? LAATodayRoutineEngine.defaultBlockDurationMinutes
        let end = min(24 * 60, start + max(5, duration))
        return "\(LAATodayRoutineEngine.formatMinutes(start))–\(LAATodayRoutineEngine.formatMinutes(end))"
    }

    var body: some View {
        let blockPalette = LAATodayCalendarPalette.routinePalette(for: item.period, palette: palette)
        return VStack(alignment: .leading, spacing: LAASpace.s16) {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                Text(verbatim: LAACopy.Today.sectionRoutine.uppercased())
                    .laaTextStyle(.note)
                    .fontWeight(.medium)
                    .tracking(LAAType.canvas.label * 0.11)
                    .foregroundStyle(LAAColor.secondaryText)
                Text(verbatim: item.name)
                    .laaTextStyle(.heading)
                    .foregroundStyle(LAAColor.text)
            }

            VStack(alignment: .leading, spacing: LAASpace.s12) {
                detailBlock(title: "Time", body: formattedTimeRange, monospaced: true)

                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: LAACopy.Today.block)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    HStack(spacing: LAASpace.s8) {
                        Rectangle()
                            .fill(item.parsedStatus == .paused ? LAAColor.separator : blockPalette.bar)
                            .frame(width: 3, height: 14)
                            .accessibilityHidden(true)
                        Text(verbatim: item.period)
                            .laaTextStyle(.body)
                            .foregroundStyle(LAAColor.text)
                    }
                }
                .padding(.bottom, LAASpace.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }

                detailBlock(title: LAACopy.Today.action, body: item.action)
                if let firstStep = item.firstStep, !firstStep.isEmpty {
                    detailBlock(title: LAACopy.Today.firstStep, body: firstStep)
                }
                if let goalId = item.goalId, !goalId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detailBlock(title: "Goal", body: goalId)
                }
                HStack {
                    Text(verbatim: LAACopy.Today.status)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer()
                    Text(verbatim: item.parsedStatus.title)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                }
                .padding(.vertical, LAASpace.s8)
                .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            }

            HStack(spacing: LAASpace.s12) {
                Button(action: onEdit) {
                    Text(verbatim: LAACopy.Today.edit)
                }
                .laaButton(.primary)
                .accessibilityIdentifier("laa.today.routine.detail.edit")
            }

            if isWeekdayCanonical {
                Text(verbatim: "「平日」タグはAlstroemeria（Real › Habits）の正本と同期しています。")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
            }

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Text(verbatim: LAACopy.Today.delete)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
                    .frame(minHeight: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.today.routine.detail.delete")
            .confirmationDialog(Text(verbatim: "「\(item.name)」を削除しますか？"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(String(LAACopy.Today.delete), role: .destructive, action: onDelete)
                Button(String(LAACopy.cancel), role: .cancel) {}
            }
        }
    }

    private func detailBlock(title: String, body: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: title)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: body)
                .laaTextStyle(.body)
                .monospacedDigit()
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
    let activeTagName: String
    let isWeekdayCanonical: Bool
    let onCreate: (LAAOwnerRoutineCreatePayload) async -> Bool
    let onPatch: (String, LAAOwnerRoutinePatchPayload) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var period: String
    @State private var hasTime: Bool
    @State private var hour: Int
    @State private var minute: Int
    @State private var durationMinutes: Int
    @State private var action: String
    @State private var firstStep: String
    @State private var status: LAAOwnerRoutineStatus
    @State private var saving = false

    init(
        existing: LAAOwnerRoutineItem?,
        activeTagName: String,
        isWeekdayCanonical: Bool,
        onCreate: @escaping (LAAOwnerRoutineCreatePayload) async -> Bool,
        onPatch: @escaping (String, LAAOwnerRoutinePatchPayload) async -> Bool
    ) {
        self.existing = existing
        self.activeTagName = activeTagName
        self.isWeekdayCanonical = isWeekdayCanonical
        self.onCreate = onCreate
        self.onPatch = onPatch
        _name = State(initialValue: existing?.name ?? "")
        _period = State(initialValue: existing?.period ?? "午前")
        if let parsed = LAATodayRoutineEngine.parseTime(existing?.time) {
            _hasTime = State(initialValue: true)
            _hour = State(initialValue: parsed.hour)
            _minute = State(initialValue: parsed.minute)
        } else {
            _hasTime = State(initialValue: existing == nil)
            _hour = State(initialValue: 7)
            _minute = State(initialValue: 0)
        }
        _durationMinutes = State(initialValue: existing?.durationMinutes ?? LAATodayRoutineEngine.defaultBlockDurationMinutes)
        _action = State(initialValue: existing?.action ?? "")
        _firstStep = State(initialValue: existing?.firstStep ?? "")
        _status = State(initialValue: existing?.parsedStatus ?? .adopted)
    }

    private var canSave: Bool {
        !saving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var minuteChoices: [Int] {
        var values = Array(stride(from: 0, to: 60, by: 5))
        if !values.contains(minute) {
            values.append(minute)
            values.sort()
        }
        return values
    }

    private var durationOptions: [Int] {
        var values = LAATodayRoutineEngine.durationChoices
        if !values.contains(durationMinutes) {
            values.append(durationMinutes)
            values.sort()
        }
        return values
    }

    private var periodOptions: [String] {
        var values = LAATodayRoutineEngine.presetPeriods
        if !period.isEmpty && !values.contains(period) {
            values.append(period)
        }
        return values
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text(verbatim: "\(LAACopy.Today.sectionRoutine) · \(activeTagName)")) {
                    TextField(String("名前（例：朝のストレッチ）"), text: $name)
                        .laaInputTextFont()
                        .accessibilityIdentifier("laa.today.routine.editor.name")
                    Toggle(String(LAACopy.Today.startTime), isOn: $hasTime)
                        .toggleStyle(.laaLiquidGlass)
                    if hasTime {
                        HStack {
                            Picker(String("Hour"), selection: $hour) {
                                ForEach(0..<24, id: \.self) { h in
                                    Text(verbatim: String(format: "%02d", h)).tag(h)
                                }
                            }
                            Picker(String("Min"), selection: $minute) {
                                ForEach(minuteChoices, id: \.self) { m in
                                    Text(verbatim: String(format: "%02d", m)).tag(m)
                                }
                            }
                        }
                        Picker(String(LAACopy.Today.duration), selection: $durationMinutes) {
                            ForEach(durationOptions, id: \.self) { mins in
                                Text(verbatim: "\(mins)m").tag(mins)
                            }
                        }
                    }
                    Picker(String(LAACopy.Today.block), selection: $period) {
                        ForEach(periodOptions, id: \.self) { p in
                            Text(verbatim: p).tag(p)
                        }
                    }
                }

                Section(header: Text(verbatim: LAACopy.Today.detail)) {
                    TextField("", text: $action, axis: .vertical)
                        .laaInputTextFont()
                        .accessibilityLabel(Text(verbatim: "やること（詳細）"))
                        .accessibilityIdentifier("laa.today.routine.editor.action")
                        .laaInputPlaceholder("やること（詳細）", shown: action.isEmpty)
                        .lineLimit(2...5)
                    TextField(String("最初の一歩（任意）"), text: $firstStep)
                        .laaInputTextFont()
                    Picker(String(LAACopy.Today.status), selection: $status) {
                        ForEach(LAAOwnerRoutineStatus.allCases) { st in
                            Text(verbatim: st.title).tag(st)
                        }
                    }
                }

                if isWeekdayCanonical {
                    Section(footer: Text(verbatim: "「平日」タグの保存内容はAlstroemeria（Real › Habits）の正本へ即時反映されます。")) {
                        EmptyView()
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationTitle(Text(verbatim: existing == nil ? LAACopy.Today.addRoutine : "Edit Routine"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(LAACopy.cancel)) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(LAACopy.save)) {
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
        let durValue: Int? = hasTime ? durationMinutes : nil
        let ok: Bool
        if let existing {
            let patch = LAAOwnerRoutinePatchPayload(
                period: period,
                time: timeValue ?? "",
                name: trimmedName,
                action: trimmedAction.isEmpty ? trimmedName : trimmedAction,
                firstStep: trimmedStep,
                goalId: existing.goalId,
                status: status.rawValue,
                durationMinutes: durValue,
                clearDurationMinutes: !hasTime && existing.durationMinutes != nil
            )
            ok = await onPatch(existing.id, patch)
        } else {
            let payload = LAAOwnerRoutineCreatePayload(
                period: period,
                time: timeValue,
                name: trimmedName,
                action: trimmedAction.isEmpty ? trimmedName : trimmedAction,
                firstStep: trimmedStep.isEmpty ? nil : trimmedStep,
                goalId: nil,
                status: status.rawValue,
                durationMinutes: durValue
            )
            ok = await onCreate(payload)
        }
        if ok { dismiss() }
    }
}

// MARK: - Create / Rename Routine Tag Sheet

private struct LAATodayRoutineTagSheet: View {
    enum Mode {
        case create
        case rename(LAAOwnerRoutineTag)
    }

    let mode: Mode
    let availableTags: [LAAOwnerRoutineTag]
    let defaultCopySourceID: String?
    let onSave: (String, String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var copySourceID: String
    @State private var saving = false

    init(
        mode: Mode,
        availableTags: [LAAOwnerRoutineTag],
        defaultCopySourceID: String?,
        onSave: @escaping (String, String?) async -> Bool
    ) {
        self.mode = mode
        self.availableTags = availableTags
        self.defaultCopySourceID = defaultCopySourceID
        self.onSave = onSave
        switch mode {
        case .create:
            _name = State(initialValue: "")
            _copySourceID = State(initialValue: defaultCopySourceID ?? "")
        case .rename(let tag):
            _name = State(initialValue: tag.name)
            _copySourceID = State(initialValue: "")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text(verbatim: LAACopy.Today.routineTags)) {
                    TextField(String("タグ名（例：出張日・集中日）"), text: $name)
                        .laaInputTextFont()
                        .accessibilityIdentifier("laa.today.routine.tag.nameField")
                }
                if case .create = mode {
                    Section(header: Text(verbatim: "Template")) {
                        Picker(String("Copy From"), selection: $copySourceID) {
                            Text(verbatim: "Empty").tag("")
                            ForEach(availableTags) { tag in
                                Text(verbatim: tag.name).tag(tag.id)
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationTitle(Text(verbatim: {
                switch mode {
                case .create: LAACopy.Today.addTag
                case .rename: LAACopy.Today.renameTag
                }
            }()))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(LAACopy.cancel)) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(LAACopy.save)) {
                        saving = true
                        Task {
                            let source = copySourceID.isEmpty ? nil : copySourceID
                            let ok = await onSave(name, source)
                            saving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("laa.today.routine.tag.save")
                }
            }
        }
    }
}
#endif
