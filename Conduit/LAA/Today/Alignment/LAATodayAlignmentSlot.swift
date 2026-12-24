#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Store

@MainActor final class LAATodayAlignmentStore: ObservableObject {
    enum Phase: Equatable { case idle, loaded, unsupported, failed(String) }

    @Published private(set) var payload: LAATodayAlignmentPayload?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published var selectedCategory: LAATodayAlignmentCategory = .plan
    @Published var failure: String?

    private var loadsStarted = 0
    private var writeRevision = 0

    var canCreate: Bool {
        phase == .loaded && payload?.capabilities.writable == true
    }

    var visibleItems: [LAATodayAlignmentItem] {
        (payload?.items ?? []).filter(\.isVisible)
    }

    func items(for category: LAATodayAlignmentCategory) -> [LAATodayAlignmentItem] {
        LAATodayAlignmentCopy.sortedItems(visibleItems, for: category)
    }

    func categoryMeta(for category: LAATodayAlignmentCategory) -> LAATodayAlignmentCategoryMeta? {
        payload?.categories.first { $0.id == category.rawValue }
    }

    func count(for category: LAATodayAlignmentCategory) -> Int {
        if let meta = categoryMeta(for: category) { return meta.counts.total }
        return visibleItems.filter { $0.category == category }.count
    }

    func reset() {
        payload = nil
        phase = .idle
        loading = false
        saving = false
        failure = nil
    }

    func load(_ bridge: LAABridgeSession) async {
        guard bridge.status == .paired else {
            payload = nil
            phase = .idle
            failure = nil
            return
        }
        loading = true
        loadsStarted += 1
        let start = loadsStarted
        defer { if start == loadsStarted { loading = false } }
        let revision = writeRevision
        do {
            let fresh: LAATodayAlignmentPayload = try await bridge.read("/v1/owner-alignment")
            guard start == loadsStarted, revision == writeRevision else { return }
            payload = fresh
            phase = .loaded
            failure = nil
        } catch is CancellationError {
        } catch let error as LAABridgeHTTPError {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            if error.status == 404 {
                payload = nil
                phase = .unsupported
            } else {
                phase = .failed(LAATodayAlignmentCopy.actionError(error))
            }
        } catch let error as LAABridgeError {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            if case .other(status: 404, code: _) = error {
                payload = nil
                phase = .unsupported
            } else {
                phase = .failed(error.japaneseText)
            }
        } catch {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            phase = .failed(LAABridgeError.invalidResponse.japaneseText)
        }
    }

    @discardableResult
    func create(_ draft: LAATodayAlignmentDraft, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, draft.isValid, !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            let body = try Self.encodeCreateBody(draft, baseRevision: payload?.revision)
            let updated: LAATodayAlignmentPayload = try await LAAWorkHTTP.write(
                bridge,
                path: "/v1/owner-alignment/items",
                body: body,
                key: LAABridgeIdempotencyKey()
            )
            payload = updated
            phase = .loaded
            selectedCategory = draft.category
            return true
        } catch {
            await handleWriteError(error, bridge: bridge)
            return false
        }
    }

    @discardableResult
    func update(_ id: String, _ patch: LAATodayAlignmentPatch, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, LAATodayAlignmentItem.validID(id), !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            let body = try Self.encodePatchBody(patch, baseRevision: payload?.revision)
            let response: LAABridgeResponse<LAATodayAlignmentPayload> = try await bridge.request(
                method: "PATCH",
                path: "/v1/owner-alignment/items/\(id)",
                jsonBody: body
            )
            payload = response.data
            phase = .loaded
            return true
        } catch {
            await handleWriteError(error, bridge: bridge)
            return false
        }
    }

    @discardableResult
    func adopt(_ item: LAATodayAlignmentItem, bridge: LAABridgeSession) async -> Bool {
        await update(item.id, LAATodayAlignmentPatch(status: .adopted), bridge: bridge)
    }

    @discardableResult
    func toggleCompleted(_ item: LAATodayAlignmentItem, bridge: LAABridgeSession) async -> Bool {
        let next: LAATodayAlignmentStatus = (item.status == .completed) ? .adopted : .completed
        return await update(item.id, LAATodayAlignmentPatch(status: next), bridge: bridge)
    }

    @discardableResult
    func delete(_ id: String, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, LAATodayAlignmentItem.validID(id), !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            var parts = URLComponents()
            parts.path = "/v1/owner-alignment/items/\(id)"
            if let baseRevision = payload?.revision, !baseRevision.isEmpty {
                parts.queryItems = [URLQueryItem(name: "baseRevision", value: baseRevision)]
            }
            let path = parts.string ?? "/v1/owner-alignment/items/\(id)"
            let response: LAABridgeResponse<LAATodayAlignmentPayload> = try await bridge.request(
                method: "DELETE",
                path: path
            )
            payload = response.data
            phase = .loaded
            return true
        } catch {
            await handleWriteError(error, bridge: bridge)
            return false
        }
    }

    private func handleWriteError(_ error: Error, bridge: LAABridgeSession) async {
        failure = LAATodayAlignmentCopy.actionError(error)
        if let http = error as? LAABridgeHTTPError, http.status == 409 {
            await load(bridge)
        }
    }

    nonisolated static func encodeCreateBody(_ draft: LAATodayAlignmentDraft, baseRevision: String?) throws -> Data {
        let title = draft.titleJa.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = draft.bodyJa.trimmingCharacters(in: .whitespacesAndNewlines)
        var dict: [String: Any] = [
            "category": draft.category.rawValue,
            "titleJa": title,
            "bodyJa": body.isEmpty ? title : body,
            "status": draft.status.rawValue,
        ]
        let detail = draft.detailJa.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detail.isEmpty { dict["detailJa"] = detail }
        let summaryEn = draft.summaryEn.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summaryEn.isEmpty { dict["summaryEn"] = summaryEn }
        let timeframe = draft.timeframeJa.trimmingCharacters(in: .whitespacesAndNewlines)
        if !timeframe.isEmpty { dict["timeframeJa"] = timeframe }
        let targetDate = draft.targetDate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !targetDate.isEmpty { dict["targetDate"] = targetDate }
        if let rev = baseRevision, !rev.isEmpty { dict["baseRevision"] = rev }
        return try JSONSerialization.data(withJSONObject: dict)
    }

    nonisolated static func encodePatchBody(_ patch: LAATodayAlignmentPatch, baseRevision: String?) throws -> Data {
        var dict: [String: Any] = [:]
        if let cat = patch.category { dict["category"] = cat.rawValue }
        if let title = patch.titleJa?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            dict["titleJa"] = title
        }
        if let body = patch.bodyJa?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            dict["bodyJa"] = body
        }
        if let detail = patch.detailJa {
            if let v = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { dict["detailJa"] = v }
            else { dict["detailJa"] = NSNull() }
        }
        if let summaryEn = patch.summaryEn {
            if let v = summaryEn?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { dict["summaryEn"] = v }
            else { dict["summaryEn"] = NSNull() }
        }
        if let timeframe = patch.timeframeJa {
            if let v = timeframe?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { dict["timeframeJa"] = v }
            else { dict["timeframeJa"] = NSNull() }
        }
        if let targetDate = patch.targetDate {
            if let v = targetDate?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { dict["targetDate"] = v }
            else { dict["targetDate"] = NSNull() }
        }
        if let status = patch.status { dict["status"] = status.rawValue }
        if let rev = baseRevision, !rev.isEmpty { dict["baseRevision"] = rev }
        return try JSONSerialization.data(withJSONObject: dict)
    }

    #if DEBUG
    func setForTesting(_ payload: LAATodayAlignmentPayload?, phase: Phase = .loaded, failure: String? = nil) {
        self.payload = payload
        self.phase = phase
        self.failure = failure
    }
    #endif
}

// MARK: - Main View

struct LAATodayAlignmentView: View {
    @ObservedObject var store: LAATodayAlignmentStore
    let createID: Int
    let onCreateConsumed: () -> Void
    let onConnect: () -> Void
    var onOpenRoutine: (() -> Void)? = nil
    var onOpenGoals: (() -> Void)? = nil

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedPhoneItem: LAATodayAlignmentItem?
    @State private var selectedDesktopItemID: String?
    @State private var userClearedSelection = false
    @FocusState private var listFocused: Bool
    @State private var showCreateSheet = false
    @State private var editingItem: LAATodayAlignmentItem?

    nonisolated static func rowScrollID(_ itemID: String) -> String {
        "laa.today.alignment.row.\(itemID)"
    }

    nonisolated static func topAnchorID() -> String {
        "laa.today.alignment.top"
    }

    /// Menu bar commands for Focus › Align on Mac: an open editor sheet, an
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
            newTitle: LAACopy.Today.addAlignment,
            newShortcut: "n",
            newModifiers: [.command, .shift],
            canCreate: paired && canCreate && !loading && !modalPresented,
            create: create,
            canReload: paired && !loading && !modalPresented,
            reload: reload
        )
    }

    private var scale: CGFloat {
        desktop ? LAAType.platformScale : 1
    }

    private var gutterWidth: CGFloat {
        let base: CGFloat = desktop ? (92 * scale).rounded() : 78
        return dynamicTypeSize.isAccessibilitySize ? base * 1.15 : base
    }

    var body: some View {
        let categoryItems = store.items(for: store.selectedCategory)
        let byID = Dictionary(uniqueKeysWithValues: categoryItems.map { ($0.id, $0) })
        let navigableIDs = categoryItems.map(\.id)
        let selectedItem = selectedDesktopItemID.flatMap { byID[$0] }

        Group {
            if desktop {
                LAAMacListDetail(listWidth: (520 * scale).rounded(), maxShare: 0.52) {
                    listShell(categoryItems)
                        .padding(.horizontal, LAASpace.s16)
                        .padding(.top, LAASpace.s12)
                        .background(LAAColor.background)
                        .accessibilityIdentifier("laa.today.alignment.desktop.list")
                        .focusable()
                        .focusEffectDisabled()
                        .focused($listFocused)
                        // The list appears with the loading dots before a paired
                        // load finishes; claim focus only once the payload lands
                        // so ↑/↓ reach the key handler instead of a stale focus.
                        .onChange(of: store.phase, initial: true) { _, phase in
                            guard desktop else { return }
                            if phase == .loaded {
                                DispatchQueue.main.async { listFocused = true }
                            } else {
                                listFocused = false
                            }
                        }
                        .onKeyPress(.upArrow) {
                            stepDesktopSelection(by: -1, navigableIDs: navigableIDs)
                        }
                        .onKeyPress(.downArrow) {
                            stepDesktopSelection(by: 1, navigableIDs: navigableIDs)
                        }
                        .onKeyPress(.return) {
                            guard let next = LAATodaySubtabDesktopSelection.returnSelection(
                                current: selectedDesktopItemID,
                                navigableIDs: navigableIDs
                            ) else { return .ignored }
                            userClearedSelection = false
                            selectedDesktopItemID = next
                            return .handled
                        }
                        .laaMacSectionCommands(Self.macCommands(
                            paired: bridge.status == .paired,
                            canCreate: store.canCreate,
                            loading: store.loading,
                            modalPresented: showCreateSheet || editingItem != nil,
                            create: { showCreateSheet = true },
                            reload: { Task { await store.load(bridge) } }
                        ))
                } detail: {
                    if let item = selectedItem {
                        LAATodayAlignmentDetailView(
                            item: item,
                            store: store,
                            onEdit: { editingItem = item },
                            onDeleted: {
                                userClearedSelection = false
                                selectedDesktopItemID = nil
                            },
                            onOpenRoutine: onOpenRoutine,
                            onOpenGoals: onOpenGoals,
                            onClose: {
                                userClearedSelection = true
                                selectedDesktopItemID = nil
                            }
                        )
                        .id(item.id)
                    } else {
                        LAAMacEmptyDetail(symbol: "bookmark", title: LAATodayAlignmentCopy.chooseItem)
                            .background(LAAColor.background)
                    }
                }
                .onKeyPress(.escape) {
                    guard selectedDesktopItemID != nil else { return .ignored }
                    userClearedSelection = true
                    selectedDesktopItemID = nil
                    return .handled
                }
            } else {
                listShell(categoryItems)
            }
        }
        .accessibilityIdentifier("laa.today.alignment")
        .onChange(of: createID) { _, value in
            guard value > 0 else { return }
            onCreateConsumed()
            if store.canCreate { showCreateSheet = true }
        }
        .onChange(of: navigableIDs, initial: true) { _, ids in
            guard desktop else { return }
            let reconciled = LAATodaySubtabDesktopSelection.reconcile(
                current: selectedDesktopItemID,
                availableIDs: ids,
                navigableIDs: ids,
                userCleared: userClearedSelection
            )
            if selectedDesktopItemID != reconciled {
                selectedDesktopItemID = reconciled
            }
        }
        .onChange(of: store.selectedCategory) { _, _ in
            userClearedSelection = false
            selectedDesktopItemID = store.items(for: store.selectedCategory).first?.id
        }
        .laaPhoneDetail(desktop: desktop, item: $selectedPhoneItem) { item in
            NavigationStack {
                LAATodayAlignmentDetailView(
                    item: store.visibleItems.first { $0.id == item.id } ?? item,
                    store: store,
                    onEdit: {
                        let target = store.visibleItems.first { $0.id == item.id } ?? item
                        selectedPhoneItem = nil
                        editingItem = target
                    },
                    onDeleted: { selectedPhoneItem = nil },
                    onOpenRoutine: onOpenRoutine.map { open in
                        {
                            selectedPhoneItem = nil
                            open()
                        }
                    },
                    onOpenGoals: onOpenGoals.map { open in
                        {
                            selectedPhoneItem = nil
                            open()
                        }
                    },
                    onClose: { selectedPhoneItem = nil }
                )
            }
            .environmentObject(bridge)
            .laaSheetSize(.page)
        }
        .sheet(isPresented: $showCreateSheet) {
            LAATodayAlignmentEditorSheet(
                existing: nil,
                defaultCategory: store.selectedCategory
            ) { draft in
                await store.create(draft, bridge: bridge)
            } onPatch: { _, _ in
                false
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .sheet(item: $editingItem) { item in
            LAATodayAlignmentEditorSheet(
                existing: item,
                defaultCategory: item.category ?? store.selectedCategory
            ) { _ in
                false
            } onPatch: { id, patch in
                await store.update(id, patch, bridge: bridge)
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
    }

    private func stepDesktopSelection(by delta: Int, navigableIDs: [String]) -> KeyPress.Result {
        guard let next = LAATodaySubtabDesktopSelection.step(
            current: selectedDesktopItemID,
            navigableIDs: navigableIDs,
            delta: delta
        ) else { return .ignored }
        userClearedSelection = false
        selectedDesktopItemID = next
        return .handled
    }

    @ViewBuilder
    private func listShell(_ items: [LAATodayAlignmentItem]) -> some View {
        if bridge.status != .paired && store.payload == nil {
            unpairedPrompt
        } else {
            switch store.phase {
            case .idle:
                LAALoadingDots()
                    .padding(LAASpace.s24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unsupported:
                stateMessage(
                    title: LAATodayAlignmentCopy.unsupported,
                    detail: LAATodayAlignmentCopy.unsupportedDetail,
                    identifier: "laa.today.alignment.unsupported"
                )
            case .failed(let message) where store.payload == nil:
                stateMessage(
                    title: LAATodayAlignmentCopy.loadFailed,
                    detail: message,
                    identifier: "laa.today.alignment.error",
                    retry: true
                )
            default:
                loadedContent(items)
            }
        }
    }

    private func loadedContent(_ items: [LAATodayAlignmentItem]) -> some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let failure = store.failure {
                        Text(verbatim: failure)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.attention)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, LAASpace.s12)
                            .accessibilityIdentifier("laa.today.alignment.failure")
                    }

                    categoryGrid
                        .id(Self.topAnchorID())
                        .padding(.bottom, LAASpace.s16)

                    categoryHeaderBand
                        .padding(.bottom, LAASpace.s12)

                    if items.isEmpty {
                        emptyState
                    } else {
                        itemsList(items)
                            .padding(.bottom, LAASpace.s32)
                    }
                }
            }
            .refreshable { await store.load(bridge) }
            // Mac ↑/↓ moves the selection off-screen without this; the phone
            // pushes a detail sheet instead of scrolling a split list.
            .onChange(of: selectedDesktopItemID) { _, id in
                guard desktop, let id else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    scrollProxy.scrollTo(Self.rowScrollID(id))
                }
            }
            .onChange(of: store.selectedCategory) { _, _ in
                guard desktop else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    scrollProxy.scrollTo(Self.topAnchorID(), anchor: .top)
                }
            }
        }
    }

    // MARK: - 6-Category Japanese Switcher (2 rows × 3 columns, zero horizontal scroll)

    private var categoryGrid: some View {
        let topRow: [LAATodayAlignmentCategory] = [.plan, .routine, .goal]
        let bottomRow: [LAATodayAlignmentCategory] = [.mind, .principle, .experience]

        return VStack(spacing: 0) {
            categoryRow(topRow)
            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
            categoryRow(bottomRow)
            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
        }
        .accessibilityIdentifier("laa.today.alignment.categories")
    }

    private func categoryRow(_ row: [LAATodayAlignmentCategory]) -> some View {
        let hitHeight: CGFloat = desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea
        return HStack(spacing: 0) {
            ForEach(Array(row.enumerated()), id: \.element) { idx, cat in
                let selected = store.selectedCategory == cat
                let count = store.count(for: cat)
                if idx > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s16)
                        .accessibilityHidden(true)
                }
                Button {
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        store.selectedCategory = cat
                    }
                } label: {
                    HStack(spacing: LAASpace.s4) {
                        Text(verbatim: cat.titleJa)
                            .laaTextStyle(.secondary)
                            .fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if count > 0 {
                            Text(verbatim: "\(count)")
                                .laaTextStyle(.note)
                                .monospacedDigit()
                                .foregroundStyle(selected ? LAAColor.link : LAAColor.secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: hitHeight)
                    .background(selected ? LAAColor.subtleSurface : Color.clear)
                    .overlay(alignment: .bottom) {
                        if selected {
                            Rectangle()
                                .fill(LAAColor.link)
                                .frame(height: LAAStroke.ruleStrong)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(cat.accessibilityIdentifier)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var categoryHeaderBand: some View {
        let cat = store.selectedCategory
        let meta = store.categoryMeta(for: cat)
        return HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: cat.titleJa)
                    .laaTextStyle(.heading)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: meta?.subtitleJa ?? cat.subtitleJa)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            Spacer(minLength: LAASpace.s8)
            if cat == .routine, let openRoutine = onOpenRoutine {
                Button {
                    openRoutine()
                } label: {
                    Text(verbatim: LAATodayAlignmentCopy.openRoutineTab)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.link)
                        .frame(minHeight: desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.today.alignment.jump.routine")
            } else if cat == .goal, let openGoals = onOpenGoals {
                Button {
                    openGoals()
                } label: {
                    Text(verbatim: LAATodayAlignmentCopy.openGoalsTab)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.link)
                        .frame(minHeight: desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.today.alignment.jump.goals")
            } else if let meta {
                Text(verbatim: meta.noteStatusJa)
                    .laaTextStyle(.note)
                    .foregroundStyle(meta.noteStatus == "adopted" ? LAAColor.link : LAAColor.secondaryText)
            }
        }
    }

    // MARK: - Items List (Paper + Thin 1px Rules, Chronological Gutter for Plan/Routine/Goal/Experience)

    private func itemsList(_ items: [LAATodayAlignmentItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(height: LAAStroke.rule)
                        .accessibilityHidden(true)
                }
                alignmentRow(item)
                    .id(Self.rowScrollID(item.id))
            }
        }
    }

    private func alignmentRow(_ item: LAATodayAlignmentItem) -> some View {
        let isSelected = desktop && selectedDesktopItemID == item.id
        let isDone = item.status == .completed
        let showsGutter = store.selectedCategory == .plan
            || store.selectedCategory == .routine
            || store.selectedCategory == .goal
            || store.selectedCategory == .experience

        return HStack(alignment: .top, spacing: LAASpace.s12) {
            if showsGutter {
                VStack(alignment: .trailing, spacing: LAASpace.s4) {
                    Text(verbatim: item.displayWhenJa ?? "随時")
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(item.overdue ? LAAColor.attention : LAAColor.secondaryText)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                }
                .frame(width: gutterWidth, alignment: .trailing)
                .padding(.top, LAASpace.s4)

                Rectangle()
                    .fill(item.status == .adopted ? LAAColor.link : LAAColor.separator)
                    .frame(width: item.status == .adopted ? LAAStroke.ruleStrong : LAAStroke.rule)
                    .frame(minHeight: LAASpace.s24)
                    .accessibilityHidden(true)
            }

            Button {
                if desktop {
                    userClearedSelection = false
                    selectedDesktopItemID = item.id
                } else {
                    selectedPhoneItem = item
                }
            } label: {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: item.statusSymbol)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(statusColor(for: item))
                            .accessibilityLabel(Text(verbatim: item.statusLabelJa))
                        Text(verbatim: item.titleJa)
                            .laaTextStyle(.body)
                            .fontWeight(.medium)
                            .foregroundStyle(isDone ? LAAColor.secondaryText : LAAColor.text)
                            .strikethrough(isDone, color: LAAColor.secondaryText)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: LAASpace.s8)
                        Text(verbatim: item.statusLabelJa)
                            .laaTextStyle(.note)
                            .foregroundStyle(statusColor(for: item))
                    }

                    if !item.bodyJa.isEmpty && item.bodyJa != item.titleJa {
                        Text(verbatim: item.bodyJa)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if store.selectedCategory == .plan && item.editable {
                Button {
                    Task { await store.toggleCompleted(item, bridge: bridge) }
                } label: {
                    LAAIconImage(isDone ? .requirementDone : .requirementOpen, size: LAAIconSize.inline)
                        .foregroundStyle(isDone ? LAAColor.link : LAAColor.secondaryText)
                        .frame(
                            width: desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea,
                            height: desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.saving)
                .accessibilityLabel(Text(verbatim: isDone ? LAATodayAlignmentCopy.markReopen : LAATodayAlignmentCopy.markComplete))
                .accessibilityIdentifier("laa.today.alignment.toggle.\(item.id)")
            }
        }
        .padding(.vertical, LAASpace.s12)
        .padding(.horizontal, isSelected ? LAASpace.s8 : 0)
        .background(isSelected ? LAAColor.subtleSurface : Color.clear, in: RoundedRectangle(cornerRadius: LAARadius.selection))
        .accessibilityIdentifier("laa.today.alignment.row.\(item.id)")
    }

    private func statusColor(for item: LAATodayAlignmentItem) -> Color {
        if item.overdue { return LAAColor.attention }
        switch item.status {
        case .adopted: return LAAColor.link
        case .completed: return LAAColor.secondaryText
        case .draft, .paused, nil: return LAAColor.secondaryText
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Text(verbatim: "\(store.selectedCategory.titleJa)の項目はまだありません。")
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: LAATodayAlignmentCopy.emptyDetail)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, LAASpace.s24)
        .accessibilityIdentifier("laa.today.alignment.empty")
    }

    private var unpairedPrompt: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            Text(verbatim: LAACopy.macOffline)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: LAATodayAlignmentCopy.unpairedDetail)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Button { onConnect() } label: { Text(verbatim: LAACopy.pairingTitle) }
                .laaButton(.secondary)
        }
        .padding(LAASpace.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func stateMessage(title: String, detail: String, identifier: String, retry: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            Text(verbatim: title)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: detail)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            if retry {
                Button { Task { await store.load(bridge) } } label: { Text(verbatim: LAACopy.macRefresh) }
                    .laaButton(.secondary)
            }
        }
        .padding(LAASpace.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Detail View

struct LAATodayAlignmentDetailView: View {
    let item: LAATodayAlignmentItem
    @ObservedObject var store: LAATodayAlignmentStore
    let onEdit: () -> Void
    let onDeleted: () -> Void
    var onOpenRoutine: (() -> Void)? = nil
    var onOpenGoals: (() -> Void)? = nil
    let onClose: () -> Void

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s16) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                    Text(verbatim: item.category?.titleJa ?? "")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: "·")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: "\(item.statusSymbol) \(item.statusLabelJa)")
                        .laaTextStyle(.note)
                        .foregroundStyle(item.status == .adopted ? LAAColor.link : LAAColor.secondaryText)
                    Spacer(minLength: LAASpace.s8)
                    Text(verbatim: item.origin.labelJa)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }

                Text(verbatim: item.titleJa)
                    .laaTextStyle(.title)
                    .foregroundStyle(LAAColor.text)

                if let when = item.displayWhenJa {
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: "時期")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: when)
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(item.overdue ? LAAColor.attention : LAAColor.text)
                    }
                }

                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)
                    .accessibilityHidden(true)

                Text(verbatim: item.bodyJa)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail = item.detailJa, !detail.isEmpty {
                    VStack(alignment: .leading, spacing: LAASpace.s4) {
                        Text(verbatim: "補足")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: detail)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let summaryEn = item.summaryEn, !summaryEn.isEmpty {
                    VStack(alignment: .leading, spacing: LAASpace.s4) {
                        Text(verbatim: LAATodayAlignmentCopy.agentSummaryHeading)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: summaryEn)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let sourceNote = item.sourceNote, !sourceNote.isEmpty {
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: LAATodayAlignmentCopy.noteSourceLabel)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: sourceNote)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }

                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)
                    .accessibilityHidden(true)

                actionBar
            }
            .padding(LAASpacing.horizontal)
            .padding(.vertical, LAASpace.s16)
        }
        .background(LAAColor.background)
        .navigationTitle(Text(verbatim: desktop ? "" : (item.category?.titleJa ?? LAACopy.Today.sectionAlignment)))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !desktop {
                ToolbarItem(placement: .cancellationAction) {
                    Button { onClose() } label: { Text(verbatim: LAACopy.Today.done) }
                }
            }
        }
        .confirmationDialog(
            LAATodayAlignmentCopy.deleteConfirmTitle,
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(LAACopy.Today.delete, role: .destructive) {
                Task {
                    if await store.delete(item.id, bridge: bridge) {
                        onDeleted()
                    }
                }
            }
        } message: {
            Text(verbatim: LAATodayAlignmentCopy.deleteConfirmBody)
        }
    }

    private var actionBar: some View {
        HStack(spacing: LAASpace.s12) {
            if item.editable && item.status == .draft {
                Button {
                    Task { _ = await store.adopt(item, bridge: bridge) }
                } label: {
                    Text(verbatim: LAATodayAlignmentCopy.adoptAction)
                }
                .laaButton(.primary)
                .disabled(store.saving)
                .accessibilityIdentifier("laa.today.alignment.detail.adopt")
            }

            if item.editable && item.category == .plan {
                Button {
                    Task { _ = await store.toggleCompleted(item, bridge: bridge) }
                } label: {
                    Text(verbatim: item.status == .completed ? LAATodayAlignmentCopy.markReopen : LAATodayAlignmentCopy.markComplete)
                }
                .laaButton(.secondary)
                .disabled(store.saving)
                .accessibilityIdentifier("laa.today.alignment.detail.complete")
            }

            if item.editable {
                Button { onEdit() } label: { Text(verbatim: LAACopy.Today.edit) }
                    .laaButton(.secondary)
                    .accessibilityIdentifier("laa.today.alignment.detail.edit")
                Spacer(minLength: LAASpace.s8)
                Button(role: .destructive) { confirmDelete = true } label: { Text(verbatim: LAACopy.Today.delete) }
                    .laaButton(.secondary)
                    .accessibilityIdentifier("laa.today.alignment.detail.delete")
            } else if item.origin == .habits, let openRoutine = onOpenRoutine {
                Button { openRoutine() } label: { Text(verbatim: LAATodayAlignmentCopy.openRoutineTab) }
                    .laaButton(.secondary)
            } else if item.origin == .planYAML, let openGoals = onOpenGoals {
                Button { openGoals() } label: { Text(verbatim: LAATodayAlignmentCopy.openGoalsTab) }
                    .laaButton(.secondary)
            }
        }
    }
}

// MARK: - Create / Edit Sheet

struct LAATodayAlignmentEditorSheet: View {
    let existing: LAATodayAlignmentItem?
    let defaultCategory: LAATodayAlignmentCategory
    let onCreate: (LAATodayAlignmentDraft) async -> Bool
    let onPatch: (String, LAATodayAlignmentPatch) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var draft = LAATodayAlignmentDraft()
    @State private var submitting = false

    init(
        existing: LAATodayAlignmentItem?,
        defaultCategory: LAATodayAlignmentCategory,
        onCreate: @escaping (LAATodayAlignmentDraft) async -> Bool,
        onPatch: @escaping (String, LAATodayAlignmentPatch) async -> Bool
    ) {
        self.existing = existing
        self.defaultCategory = defaultCategory
        self.onCreate = onCreate
        self.onPatch = onPatch
        if let existing {
            _draft = State(initialValue: LAATodayAlignmentDraft(
                category: existing.category ?? defaultCategory,
                titleJa: existing.titleJa,
                bodyJa: existing.bodyJa,
                detailJa: existing.detailJa ?? "",
                summaryEn: existing.summaryEn ?? "",
                timeframeJa: existing.timeframeJa ?? "",
                targetDate: existing.targetDate ?? "",
                status: existing.status ?? .adopted
            ))
        } else {
            _draft = State(initialValue: LAATodayAlignmentDraft(category: defaultCategory))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $draft.category) {
                        ForEach(LAATodayAlignmentCategory.allCases) { cat in
                            Text(verbatim: cat.titleJa).tag(cat)
                        }
                    } label: {
                        Text(verbatim: "区分")
                    }
                    Picker(selection: $draft.status) {
                        ForEach(LAATodayAlignmentStatus.allCases) { st in
                            Text(verbatim: st.labelJa).tag(st)
                        }
                    } label: {
                        Text(verbatim: "状態")
                    }
                } header: {
                    Text(verbatim: "区分・状態")
                }

                Section {
                    TextField(text: $draft.titleJa, prompt: Text(verbatim: "タイトル（日本語）")) {
                        Text(verbatim: "タイトル（日本語）")
                    }
                    .laaInputTextFont()
                    .accessibilityIdentifier("laa.today.alignment.editor.title")
                    TextField(text: $draft.bodyJa, prompt: Text(verbatim: ""), axis: .vertical) {
                        Text(verbatim: "内容・やること（日本語）")
                    }
                    .laaInputTextFont()
                    .accessibilityIdentifier("laa.today.alignment.editor.body")
                    .laaInputPlaceholder("内容・やること（日本語）", shown: draft.bodyJa.isEmpty)
                    .lineLimit(3...6)
                    TextField(text: $draft.detailJa, prompt: Text(verbatim: ""), axis: .vertical) {
                        Text(verbatim: "補足・最初の一歩（任意）")
                    }
                    .laaInputTextFont()
                    .laaInputPlaceholder("補足・最初の一歩（任意）", shown: draft.detailJa.isEmpty)
                    .lineLimit(2...4)
                } header: {
                    Text(verbatim: "日本語表示（Hortensia）")
                }

                Section {
                    TextField(text: $draft.timeframeJa, prompt: Text(verbatim: "時期ラベル（例：2026年12月・平日・土台）")) {
                        Text(verbatim: "時期ラベル")
                    }
                    .laaInputTextFont()
                    TextField(text: $draft.targetDate, prompt: Text(verbatim: "期日（YYYY-MM-DD）")) {
                        Text(verbatim: "期日")
                    }
                    .laaInputTextFont()
                    .keyboardType(.numbersAndPunctuation)
                } header: {
                    Text(verbatim: "時期・時系列（任意）")
                }

                Section {
                    TextField(text: $draft.summaryEn, prompt: Text(verbatim: "Optional concise English summary for Agents")) {
                        Text(verbatim: LAATodayAlignmentCopy.agentSummaryHeading)
                    }
                    .laaInputTextFont()
                } header: {
                    Text(verbatim: LAATodayAlignmentCopy.agentSummaryHeading)
                }
            }
            .navigationTitle(Text(verbatim: existing == nil ? LAACopy.Today.addAlignment : LAACopy.Today.edit))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(verbatim: LAACopy.Today.done) }
                        .disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        Text(verbatim: existing == nil ? LAACopy.Today.add : LAACopy.Today.done)
                    }
                    .disabled(!draft.isValid || submitting)
                    .accessibilityIdentifier("laa.today.alignment.editor.save")
                }
            }
        }
    }

    private func submit() async {
        submitting = true
        defer { submitting = false }
        let ok: Bool
        if let existing {
            let patch = LAATodayAlignmentPatch(
                category: draft.category,
                titleJa: draft.titleJa,
                bodyJa: draft.bodyJa,
                detailJa: .some(draft.detailJa),
                summaryEn: .some(draft.summaryEn),
                timeframeJa: .some(draft.timeframeJa),
                targetDate: .some(draft.targetDate),
                status: draft.status
            )
            ok = await onPatch(existing.id, patch)
        } else {
            ok = await onCreate(draft)
        }
        if ok { dismiss() }
    }
}
#endif
