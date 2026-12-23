#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Store

@MainActor final class LAATodayGoalsStore: ObservableObject {
    enum Phase: Equatable { case idle, loaded, unsupported, failed(String) }

    @Published private(set) var payload: LAATodayGoalsPayload?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published var horizon: LAATodayGoalHorizon = .short
    @Published var failure: String?

    private var loadsStarted = 0
    private var writeRevision = 0

    var canCreate: Bool {
        phase == .loaded && payload?.capabilities.writable == true
    }

    var visibleGoals: [LAATodayGoal] {
        (payload?.goals ?? []).filter(\.isVisible)
    }

    func goals(for horizon: LAATodayGoalHorizon) -> [LAATodayGoal] {
        visibleGoals.filter { $0.horizon == horizon }
    }

    func openCount(for horizon: LAATodayGoalHorizon) -> Int {
        visibleGoals.filter { $0.horizon == horizon && $0.isOpen }.count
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
            let fresh: LAATodayGoalsPayload = try await bridge.read("/v1/owner-goals")
            guard start == loadsStarted, revision == writeRevision else { return }
            payload = fresh
            phase = .loaded
        } catch is CancellationError {
        } catch let error as LAABridgeHTTPError {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            if error.status == 404 {
                payload = nil
                phase = .unsupported
            } else {
                phase = .failed(LAATodayGoalsCopy.actionError(error))
            }
        } catch let error as LAABridgeError {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            if case .other(status: 404, code: _) = error {
                payload = nil
                phase = .unsupported
            } else {
                phase = .failed(LAATodayGoalsCopy.actionError(error, language: AppLanguage.current))
            }
        } catch {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            phase = .failed(LAATodayGoalsCopy.actionError(LAABridgeError.invalidResponse, language: AppLanguage.current))
        }
    }

    @discardableResult
    func create(_ draft: LAATodayGoalDraft, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, draft.isValid, !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            let body = try Self.encodeCreateBody(draft, baseRevision: payload?.revision)
            let updated: LAATodayGoalsPayload = try await LAAWorkHTTP.write(
                bridge,
                path: "/v1/owner-goals",
                body: body,
                key: LAABridgeIdempotencyKey()
            )
            payload = updated
            phase = .loaded
            if let chosen = draft.horizon { horizon = chosen }
            return true
        } catch {
            await handleWriteError(error, bridge: bridge)
            return false
        }
    }

    @discardableResult
    func update(_ id: String, _ patch: LAATodayGoalPatch, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, LAATodayGoal.validID(id), !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            let body = try Self.encodePatchBody(patch, baseRevision: payload?.revision)
            let response: LAABridgeResponse<LAATodayGoalsPayload> = try await bridge.request(
                method: "PATCH",
                path: "/v1/owner-goals/\(id)",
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
    func delete(_ id: String, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, LAATodayGoal.validID(id), !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            var parts = URLComponents()
            parts.path = "/v1/owner-goals/\(id)"
            if let baseRevision = payload?.revision, !baseRevision.isEmpty {
                parts.queryItems = [URLQueryItem(name: "baseRevision", value: baseRevision)]
            }
            let deletePath = parts.string ?? "/v1/owner-goals/\(id)"
            let response: LAABridgeResponse<LAATodayGoalsPayload> = try await bridge.request(
                method: "DELETE",
                path: deletePath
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
    func addMilestone(goal goalID: String, title: String, targetDate: String?, bridge: LAABridgeSession) async -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bridge.status == .paired, LAATodayGoal.validID(goalID), !trimmed.isEmpty, !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            var dict: [String: Any] = ["title": trimmed]
            if let targetDate, !targetDate.isEmpty { dict["targetDate"] = targetDate }
            if let rev = payload?.revision, !rev.isEmpty { dict["baseRevision"] = rev }
            let body = try JSONSerialization.data(withJSONObject: dict)
            let updated: LAATodayGoalsPayload = try await LAAWorkHTTP.write(
                bridge,
                path: "/v1/owner-goals/\(goalID)/milestones",
                body: body,
                key: LAABridgeIdempotencyKey()
            )
            payload = updated
            phase = .loaded
            return true
        } catch {
            await handleWriteError(error, bridge: bridge)
            return false
        }
    }

    @discardableResult
    func setMilestone(_ milestoneID: String, done: Bool, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, LAATodayGoal.validID(milestoneID), !saving else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            var dict: [String: Any] = ["done": done]
            if let rev = payload?.revision, !rev.isEmpty { dict["baseRevision"] = rev }
            let body = try JSONSerialization.data(withJSONObject: dict)
            let response: LAABridgeResponse<LAATodayGoalsPayload> = try await bridge.request(
                method: "PATCH",
                path: "/v1/owner-goals/milestones/\(milestoneID)",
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
    func setProfitTarget(month: String, yen: Int?, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired, !saving else { return false }
        guard month.range(of: #"^\d{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil else { return false }
        saving = true
        failure = nil
        writeRevision += 1
        defer { saving = false }
        do {
            let dict: [String: Any] = ["targetYen": yen ?? NSNull()]
            let body = try JSONSerialization.data(withJSONObject: dict)
            let response: LAABridgeResponse<LAATodayGoalsPayload> = try await bridge.request(
                method: "PUT",
                path: "/v1/owner-goals/profit-target/\(month)",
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

    private func handleWriteError(_ error: Error, bridge: LAABridgeSession) async {
        if let http = error as? LAABridgeHTTPError, http.status == 409 && http.code == "plan_conflict" {
            await load(bridge)
            failure = LAATodayGoalsCopy.conflictReloaded
            return
        }
        failure = LAATodayGoalsCopy.actionError(error)
    }

    static func encodeCreateBody(_ draft: LAATodayGoalDraft, baseRevision: String?) throws -> Data {
        var dict: [String: Any] = [
            "title": draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
            "successCriteria": draft.successCriteria.trimmingCharacters(in: .whitespacesAndNewlines),
            "status": draft.status.rawValue,
        ]
        if let date = draft.targetDate, !date.isEmpty {
            dict["targetDate"] = date
        } else {
            dict["targetDate"] = NSNull()
        }
        if let horizon = draft.horizon {
            dict["horizon"] = horizon.rawValue
        }
        if let note = draft.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            dict["note"] = note
        }
        if let rev = baseRevision, !rev.isEmpty {
            dict["baseRevision"] = rev
        }
        return try JSONSerialization.data(withJSONObject: dict)
    }

    static func encodePatchBody(_ patch: LAATodayGoalPatch, baseRevision: String?) throws -> Data {
        var dict: [String: Any] = [:]
        if let title = patch.title { dict["title"] = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let criteria = patch.successCriteria { dict["successCriteria"] = criteria.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let targetDate = patch.targetDate {
            if let value = targetDate, !value.isEmpty { dict["targetDate"] = value }
            else { dict["targetDate"] = NSNull() }
        }
        if let horizon = patch.horizon {
            dict["horizon"] = horizon?.rawValue ?? NSNull()
        }
        if let status = patch.status { dict["status"] = status.rawValue }
        if let note = patch.note {
            if let value = note?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { dict["note"] = value }
            else { dict["note"] = NSNull() }
        }
        if let rev = baseRevision, !rev.isEmpty { dict["baseRevision"] = rev }
        return try JSONSerialization.data(withJSONObject: dict)
    }

    #if DEBUG
    func setForTesting(_ payload: LAATodayGoalsPayload?, phase: Phase = .loaded, failure: String? = nil) {
        self.payload = payload
        self.phase = phase
        self.failure = failure
    }
    #endif
}

// MARK: - Timeline Band Palette (SPEC.md sections C & E, DESIGN.md exception `timeline-category`)

private struct LAATodayGoalBandPalette {
    let bar: Color
    let tint: Color

    private struct RGB {
        let r: Double
        let g: Double
        let b: Double
    }

    /// Harmonized slot bar colours from SPEC.md section C (`palette.py` verified):
    /// Short = s2 teal (`#016569` / `#64CACF`),
    /// Mid   = s5 indigo (`#445392` / `#A2B4F5`),
    /// Long  = s6 mauve (`#754178` / `#D7A3D9`).
    private static func barRGB(for band: LAATodayGoalsTimelineBand, isDark: Bool) -> RGB {
        switch (band, isDark) {
        case (.short, false): RGB(r: 1.0 / 255.0, g: 101.0 / 255.0, b: 105.0 / 255.0)
        case (.short, true): RGB(r: 100.0 / 255.0, g: 202.0 / 255.0, b: 207.0 / 255.0)
        case (.mid, false): RGB(r: 68.0 / 255.0, g: 83.0 / 255.0, b: 146.0 / 255.0)
        case (.mid, true): RGB(r: 162.0 / 255.0, g: 180.0 / 255.0, b: 245.0 / 255.0)
        case (.long, false): RGB(r: 117.0 / 255.0, g: 65.0 / 255.0, b: 120.0 / 255.0)
        case (.long, true): RGB(r: 215.0 / 255.0, g: 163.0 / 255.0, b: 217.0 / 255.0)
        }
    }

    static func resolve(_ band: LAATodayGoalsTimelineBand, palette: LAAPalette) -> Self {
        let bar = barRGB(for: band, isDark: palette.isDark)
        let surface = palette.raw.surface
        let alpha = palette.isDark ? 0.14 : 0.10
        let tintR = bar.r * alpha + surface.red * (1 - alpha)
        let tintG = bar.g * alpha + surface.green * (1 - alpha)
        let tintB = bar.b * alpha + surface.blue * (1 - alpha)
        return Self(
            // laa-design:allow hard-colour timeline-category
            bar: Color(.sRGB, red: bar.r, green: bar.g, blue: bar.b, opacity: 1),
            // laa-design:allow hard-colour timeline-category
            tint: Color(.sRGB, red: tintR, green: tintG, blue: tintB, opacity: 1)
        )
    }
}

// MARK: - Main View

struct LAATodayGoalsView: View {
    @ObservedObject var store: LAATodayGoalsStore
    let createID: Int
    let onCreateConsumed: () -> Void
    let onConnect: () -> Void

    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaPalette) private var environmentPalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedPhoneGoal: LAATodayGoal?
    @State private var selectedDesktopGoalID: String?
    @State private var userClearedSelection = false
    @FocusState private var listFocused: Bool
    @State private var showCreateSheet = false
    @State private var editingGoal: LAATodayGoal?
    @State private var showProfitTargetSheet = false
    @State private var doneExpanded = false
    @State private var isJumpBarPinned = false

    nonisolated static func rowScrollID(_ goalID: String) -> String {
        "laa.today.goals.row.\(goalID)"
    }

    nonisolated static func navigableGoalIDs(
        for layout: LAATodayGoalsTimelineLayout.Result,
        doneExpanded: Bool
    ) -> [String] {
        var ids: [String] = []
        ids.reserveCapacity(
            layout.overdue.count + layout.anytime.count + (doneExpanded ? layout.done.count : 0)
            + layout.bands.reduce(0) { $0 + $1.goalCount }
        )
        for row in layout.overdue { ids.append(row.id) }
        for section in layout.bands {
            for item in section.rows {
                if case .goal(let row) = item { ids.append(row.id) }
            }
        }
        for row in layout.anytime { ids.append(row.id) }
        if doneExpanded {
            for row in layout.done { ids.append(row.id) }
        }
        return LAATodaySubtabDesktopSelection.deduplicated(ids)
    }

    /// Menu bar commands for Focus › Goals on Mac: an open editor sheet, an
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
            newTitle: LAACopy.Today.addGoal,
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
        let base: CGFloat = desktop ? (92 * scale).rounded() : 80
        return dynamicTypeSize.isAccessibilitySize ? base * 1.15 : base
    }

    private var axisBarWidth: CGFloat { 3 }
    private var axisToContentGap: CGFloat { desktop ? LAASpace.s8 : LAASpace.s12 }

    private var activePalette: LAAPalette {
        let isDark = colorScheme == .dark
        if environmentPalette.isDark == isDark {
            return environmentPalette
        }
        return LAAPalette(
            theme: LAAThemeSets.set(id: LAASelectedTheme.shared.themeID),
            dark: isDark
        )
    }

    private var todayISO: String {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-LAA_UI_TEST_TODAY_ISO"),
           arguments.indices.contains(index + 1),
           let parsed = LAATodayGoalsTimelineLayout.parseISODate(arguments[index + 1]) {
            return parsed.isoString
        }
        #endif
        return LAATodayRoutineEngine.isoDate(Date())
    }

    private var goalsByID: [String: LAATodayGoal] {
        Dictionary(uniqueKeysWithValues: store.visibleGoals.map { ($0.id, $0) })
    }

    var body: some View {
        let visible = store.visibleGoals
        let byID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        let currentTimeline = LAATodayGoalsTimelineLayout.layout(
            today: todayISO,
            goals: visible.map(\.timelineInput),
            metrics: desktop ? .mac : .phone,
            locale: LAATodayMonthAccessibility.effectiveLocale(for: appLanguage.selection)
        )
        let availableIDs = currentTimeline.orderedGoalIDs
        let navigableIDs = Self.navigableGoalIDs(for: currentTimeline, doneExpanded: doneExpanded)
        let selectedGoal = selectedDesktopGoalID.flatMap { byID[$0] }

        Group {
            if desktop {
                LAAMacListDetail(listWidth: (520 * scale).rounded(), maxShare: 0.52) {
                    listShell(currentTimeline)
                        .padding(.horizontal, LAASpace.s16)
                        .padding(.top, LAASpace.s12)
                        .background(LAAColor.background)
                        .accessibilityIdentifier("laa.today.goals.desktop.list")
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
                                current: selectedDesktopGoalID,
                                navigableIDs: navigableIDs
                            ) else { return .ignored }
                            userClearedSelection = false
                            selectedDesktopGoalID = next
                            return .handled
                        }
                        .laaMacSectionCommands(Self.macCommands(
                            paired: bridge.status == .paired,
                            canCreate: store.canCreate,
                            loading: store.loading,
                            modalPresented: showCreateSheet || editingGoal != nil || showProfitTargetSheet,
                            create: { showCreateSheet = true },
                            reload: { Task { await store.load(bridge) } }
                        ))
                } detail: {
                    if let goal = selectedGoal {
                        LAATodayGoalDetailView(
                            goal: goal,
                            store: store,
                            onEdit: { editingGoal = goal },
                            onDeleted: {
                                userClearedSelection = false
                                selectedDesktopGoalID = nil
                            },
                            onClose: {
                                userClearedSelection = true
                                selectedDesktopGoalID = nil
                            }
                        )
                        .id(goal.id)
                    } else {
                        LAAMacEmptyDetail(symbol: "target", title: LAATodayGoalsCopy.chooseGoal(language: appLanguage.selection))
                            .background(LAAColor.background)
                    }
                }
                .onKeyPress(.escape) {
                    guard selectedDesktopGoalID != nil else { return .ignored }
                    userClearedSelection = true
                    selectedDesktopGoalID = nil
                    return .handled
                }
            } else {
                listShell(currentTimeline)
            }
        }
        .accessibilityIdentifier("laa.today.goals")
        #if DEBUG
        .task { await debugLaunch() }
        #endif
        .onChange(of: createID) { _, value in
            guard value > 0 else { return }
            onCreateConsumed()
            if store.canCreate { showCreateSheet = true }
        }
        .onChange(of: availableIDs, initial: true) { _, ids in
            guard desktop else { return }
            let reconciled = LAATodaySubtabDesktopSelection.reconcile(
                current: selectedDesktopGoalID,
                availableIDs: ids,
                navigableIDs: navigableIDs,
                userCleared: userClearedSelection
            )
            if selectedDesktopGoalID != reconciled {
                selectedDesktopGoalID = reconciled
            }
        }
        .laaPhoneDetail(desktop: desktop, item: $selectedPhoneGoal) { goal in
            NavigationStack {
                LAATodayGoalDetailView(
                    goal: store.visibleGoals.first { $0.id == goal.id } ?? goal,
                    store: store,
                    onEdit: {
                        let target = store.visibleGoals.first { $0.id == goal.id } ?? goal
                        selectedPhoneGoal = nil
                        editingGoal = target
                    },
                    onDeleted: { selectedPhoneGoal = nil },
                    onClose: { selectedPhoneGoal = nil }
                )
            }
            .environmentObject(bridge)
            .laaSheetSize(.page)
        }
        .sheet(isPresented: $showCreateSheet) {
            LAATodayGoalEditorSheet(existing: nil, defaultHorizon: store.horizon) { draft in
                await store.create(draft, bridge: bridge)
            } onPatch: { _, _ in
                false
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .sheet(item: $editingGoal) { goal in
            LAATodayGoalEditorSheet(existing: goal, defaultHorizon: goal.horizon ?? store.horizon) { _ in
                false
            } onPatch: { id, patch in
                await store.update(id, patch, bridge: bridge)
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .sheet(isPresented: $showProfitTargetSheet) {
            LAATodayProfitTargetSheet(
                month: store.payload?.profitTarget?.month ?? String(todayISO.prefix(7)),
                currentTargetYen: store.payload?.profitTarget?.targetYen
            ) { month, yen in
                await store.setProfitTarget(month: month, yen: yen, bridge: bridge)
            }
            .laaSheetSize(.form)
        }
    }

    #if DEBUG
    /// Window shots without typing (`scripts/laa/mac-screens.sh --fixture goals`):
    /// pairs with the local synthetic fixture only when `-LAA_UI_TEST_ISOLATED_BRIDGE`
    /// and `-LAA_UI_TEST_PAIR_CODE` are passed, keeping credentials strictly in memory.
    @MainActor private func debugLaunch() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE"),
              let index = arguments.firstIndex(of: "-LAA_UI_TEST_PAIR_CODE"),
              arguments.indices.contains(index + 1),
              bridge.status != .paired else { return }
        let code = arguments[index + 1]
        try? await bridge.pair(address: LAABridgeEndpoint.defaultAddress, code: code, name: "Goals UI fixture")
        if bridge.status == .paired {
            await store.load(bridge)
        }
    }
    #endif

    @ViewBuilder
    private func listShell(_ layout: LAATodayGoalsTimelineLayout.Result) -> some View {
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
                    title: LAATodayGoalsCopy.unsupported(language: appLanguage.selection),
                    detail: LAATodayGoalsCopy.unsupportedDetail(language: appLanguage.selection),
                    identifier: "laa.today.goals.unsupported"
                )
            case .failed(let message) where store.payload == nil:
                stateMessage(
                    title: LAATodayGoalsCopy.loadFailed(language: appLanguage.selection),
                    detail: message,
                    identifier: "laa.today.goals.error",
                    retry: true
                )
            default:
                loadedContent(layout)
            }
        }
    }

    private func loadedContent(_ layout: LAATodayGoalsTimelineLayout.Result) -> some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    if let payload = store.payload, !payload.capabilities.writable {
                        Text(verbatim: LAATodayGoalsCopy.readOnlyNote(language: appLanguage.selection))
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.attention)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, LAASpace.s12)
                            .accessibilityIdentifier("laa.today.goals.readonly")
                    }

                    if let failure = store.failure {
                        Text(verbatim: failure)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.attention)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, LAASpace.s12)
                            .accessibilityIdentifier("laa.today.goals.failure")
                    }

                    monthlyTargetRow

                    if store.visibleGoals.isEmpty {
                        emptyState
                    } else {
                        Section {
                            timelineBody(layout)
                                .padding(.top, LAASpace.s16)
                                .padding(.bottom, LAASpace.s32)
                        } header: {
                            jumpChipsHeader(scrollProxy: scrollProxy)
                        }
                    }
                }
            }
            .coordinateSpace(name: "laa.today.goals.scroll")
            .refreshable { await store.load(bridge) }
            .onChange(of: selectedDesktopGoalID) { _, id in
                guard desktop, let id else { return }
                let still = reduceMotion || forceReduceMotion
                withAnimation(LAAGlassMotion.spring(.snappy, reduceMotion: still)) {
                    scrollProxy.scrollTo(Self.rowScrollID(id))
                }
            }
        }
    }

    private func stepDesktopSelection(by delta: Int, navigableIDs: [String]) -> KeyPress.Result {
        guard let next = LAATodaySubtabDesktopSelection.step(
            current: selectedDesktopGoalID,
            navigableIDs: navigableIDs,
            delta: delta
        ) else { return .ignored }
        userClearedSelection = false
        selectedDesktopGoalID = next
        return .handled
    }

    private var emptyState: some View {
        VStack(spacing: LAASpace.s8) {
            Text(verbatim: LAACopy.Today.noGoals)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: LAATodayGoalsCopy.emptyDetail(language: appLanguage.selection))
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, LAASpace.s32)
        .accessibilityIdentifier("laa.today.goals.empty")
    }

    // MARK: - Monthly Target Row (SPEC.md section E)

    private var monthlyTargetRow: some View {
        let pt = store.payload?.profitTarget
        let targetYen = pt?.targetYen
        let realizedYen = pt?.realizedYen
        let ratio = pt?.progressRatio
        let percent: Int? = {
            guard let target = targetYen, target > 0, let realized = realizedYen else { return nil }
            return max(0, Int((Double(realized) / Double(target) * 100.0).rounded()))
        }()

        return Button {
            showProfitTargetSheet = true
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: LAACopy.Today.monthlyTarget)
                    .laaTextStyle(.note)
                    .fontWeight(.medium)
                    .textCase(.uppercase)
                    .tracking(1.3)
                    .foregroundStyle(LAAColor.secondaryText)

                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                    if let target = targetYen {
                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                            if pt?.isProvisional == true {
                                Text(verbatim: "○")
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .accessibilityLabel(Text(verbatim: LAATodayGoalsCopy.provisionalHint(language: appLanguage.selection)))
                            }
                            if let realized = realizedYen {
                                Text(verbatim: LAATodayGoalsCopy.formatYen(realized))
                                    .laaTextStyle(.body)
                                    .fontWeight(.medium)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.text)
                                Text(verbatim: "/ \(LAATodayGoalsCopy.formatYen(target))")
                                    .laaTextStyle(.secondary)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                            } else {
                                Text(verbatim: LAATodayGoalsCopy.formatYen(target))
                                    .laaTextStyle(.body)
                                    .fontWeight(.medium)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.text)
                            }
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    } else {
                        Text(verbatim: "○")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityLabel(Text(verbatim: LAATodayGoalsCopy.noTargetSet(language: appLanguage.selection)))
                    }

                    Spacer(minLength: LAASpace.s8)

                    if let percent {
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text(verbatim: "\(percent)")
                                .laaTextStyle(.heading)
                                .fontWeight(.medium)
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.text)
                            Text(verbatim: "%")
                                .laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                    }
                }
                .padding(.top, LAASpace.s4)

                canonThinMeter(ratio: ratio)
                    .padding(.top, LAASpace.s8)
            }
            .padding(LAASpace.s16)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                    .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(store.payload?.capabilities.writable == false)
        .accessibilityIdentifier("laa.today.goals.profit-target")
    }

    private func canonThinMeter(ratio: Double?) -> some View {
        LAAUsageMeterTrack(
            fraction: ratio,
            mode: .progress,
            animates: false,
            blockHeight: 5
        )
    }

    // MARK: - Pinned Jump Chips (Short / Mid / Long)

    private func bandAnchorID(_ band: LAATodayGoalsTimelineBand) -> String {
        "laa.today.goals.band.anchor.\(band.rawValue)"
    }

    private func jumpChipsHeader(scrollProxy: ScrollViewProxy) -> some View {
        let chips = HStack(spacing: LAASpace.s8) {
            ForEach(LAATodayGoalHorizon.allCases) { item in
                let bandPalette = LAATodayGoalBandPalette.resolve(item.timelineBand, palette: activePalette)
                Button {
                    store.horizon = item
                    let anchor = bandAnchorID(item.timelineBand)
                    let still = reduceMotion || forceReduceMotion
                    if still {
                        scrollProxy.scrollTo(anchor, anchor: .top)
                    } else {
                        withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: still)) {
                            scrollProxy.scrollTo(anchor, anchor: .top)
                        }
                    }
                } label: {
                    HStack(spacing: LAASpace.s8) {
                        Rectangle()
                            .fill(bandPalette.bar)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(verbatim: item.title)
                            .laaTextStyle(.secondary)
                            .fontWeight(.medium)
                            .foregroundStyle(LAAColor.text)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, LAASpace.s12)
                    .frame(height: 32 * scale)
                    .overlay {
                        RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                            .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                    }
                    .frame(minHeight: desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.today.goals.horizon.\(item.rawValue)")
            }
            Spacer(minLength: 0)
        }

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView(.horizontal, showsIndicators: false) { chips }
            } else {
                chips
            }
        }
        .padding(.top, isJumpBarPinned ? LAASpace.s8 : LAASpace.s12)
        .padding(.bottom, isJumpBarPinned ? LAASpace.s8 : 0)
        .background(LAAColor.background)
        .overlay(alignment: .bottom) {
            if isJumpBarPinned {
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.frame(in: .named("laa.today.goals.scroll")).minY < 2
        } action: { pinned in
            if isJumpBarPinned != pinned {
                isJumpBarPinned = pinned
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: LAATodayGoalsCopy.jumpLabel))
    }

    // MARK: - Chronological Axis Body

    private func timelineBody(_ layout: LAATodayGoalsTimelineLayout.Result) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !layout.overdue.isEmpty {
                overdueZone(layout.overdue)
            }

            nowRow(dateLabel: layout.todayLabel)

            ForEach(layout.bands) { section in
                bandZone(section)
            }

            if !layout.anytime.isEmpty {
                anytimeSection(layout.anytime)
            }

            if !layout.done.isEmpty {
                doneSection(layout.done, topGap: layout.anytime.isEmpty)
            }
        }
    }

    private func overdueZone(_ rows: [LAATodayGoalsTimelineLayout.GoalRow]) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: "▲")
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.caution)
                    .accessibilityHidden(true)
                Text(verbatim: LAATodayGoalsCopy.overdueHeading)
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.caution)
                Spacer(minLength: 0)
            }
            .padding(.top, LAASpace.s8)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("laa.today.goals.overdue")

            VStack(alignment: .leading, spacing: LAASpace.s8) {
                ForEach(rows) { row in
                    goalCard(row, barColor: LAAColor.caution, tint: LAAColor.caution.opacity(0.08),
                             borderColor: LAAColor.caution.opacity(0.35), inOverdueZone: true)
                }
            }
        }
    }

    private func nowRow(dateLabel: String) -> some View {
        HStack(alignment: .center, spacing: LAASpace.s8) {
            Text(verbatim: LAACopy.Today.nowLabel)
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.link)
            Rectangle()
                .fill(LAAColor.link)
                .frame(height: LAAStroke.ruleStrong)
                .accessibilityHidden(true)
            Text(verbatim: dateLabel)
                .laaTextStyle(.note)
                .monospacedDigit()
                .foregroundStyle(LAAColor.link)
        }
        .padding(.vertical, LAASpace.s8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.today.goals.now")
    }

    private func bandZone(_ section: LAATodayGoalsTimelineLayout.BandSection) -> some View {
        let bandPalette = LAATodayGoalBandPalette.resolve(section.band, palette: activePalette)
        let goalRows: [LAATodayGoalsTimelineLayout.GoalRow] = section.rows.compactMap {
            if case .goal(let row) = $0 { return row }
            return nil
        }

        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(spacing: LAASpace.s8) {
                Rectangle()
                    .fill(bandPalette.bar)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(verbatim: LAATodayGoalsCopy.bandTitle(section.band))
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                Spacer(minLength: 0)
            }
            .padding(.top, LAASpace.s12)
            .accessibilityAddTraits(.isHeader)
            .id(bandAnchorID(section.band))

            VStack(alignment: .leading, spacing: LAASpace.s8) {
                ForEach(goalRows) { row in
                    goalCard(row, barColor: bandPalette.bar, tint: bandPalette.tint,
                             borderColor: LAAColor.separator, inOverdueZone: false)
                }
            }
        }
        .accessibilityIdentifier("laa.today.goals.band.\(section.band.rawValue)")
    }

    // MARK: - Goal Card (Routine-style clean colored card layout, owner 2026-12-07)

    private func goalCard(
        _ row: LAATodayGoalsTimelineLayout.GoalRow,
        barColor: Color,
        tint: Color,
        borderColor: Color,
        inOverdueZone: Bool
    ) -> some View {
        let isSelected = desktop && selectedDesktopGoalID == row.id
        let isMutedStatus = row.status == .draft || row.status == .paused
        let cardShape = RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
        let resolvedBarColor = isMutedStatus ? LAAColor.separator : barColor

        return Button {
            openGoal(id: row.id)
        } label: {
            HStack(alignment: .top, spacing: LAASpace.s12) {
                if row.status == .draft {
                    Canvas { context, size in
                        var path = Path()
                        let x: CGFloat = 1.5
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(path, with: .color(resolvedBarColor), style: StrokeStyle(lineWidth: 3, dash: [4, 3]))
                    }
                    .frame(width: 3, height: 22)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                } else {
                    Rectangle()
                        .fill(resolvedBarColor)
                        .frame(width: 3)
                        .frame(minHeight: 22)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: row.title)
                            .laaTextStyle(.body)
                            .fontWeight(isMutedStatus ? .regular : .semibold)
                            .foregroundStyle(
                                isSelected ? LAAColor.link : (isMutedStatus ? LAAColor.secondaryText : LAAColor.text)
                            )
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: LAASpace.s4)

                        if let dateLabel = row.shortDateLabel {
                            Text(verbatim: dateLabel)
                                .laaTextStyle(.note)
                                .fontWeight(row.isOverdue || inOverdueZone ? .semibold : .regular)
                                .monospacedDigit()
                                .foregroundStyle(row.isOverdue || inOverdueZone ? LAAColor.caution : LAAColor.secondaryText)
                                .fixedSize()
                        }
                    }

                    HStack(alignment: .center, spacing: LAASpace.s8) {
                        if let explicitBand = row.explicitHorizonTag {
                            Text(verbatim: LAATodayGoalsCopy.bandTitle(explicitBand))
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                        if row.status == .draft || row.status == .paused {
                            Text(verbatim: LAATodayGoalsCopy.statusAccessibilityLabel(row.status))
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                        Spacer(minLength: 0)
                        if row.totalCount > 0 {
                            HStack(alignment: .firstTextBaseline, spacing: 0) {
                                Text(verbatim: "\(row.doneCount)")
                                    .laaTextStyle(.secondary)
                                    .fontWeight(.medium)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.text)
                                Text(verbatim: "/\(row.totalCount)")
                                    .laaTextStyle(.secondary)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                            .fixedSize()
                        }
                    }

                    if row.totalCount > 0 {
                        milestoneMeter(
                            nodes: row.milestoneNodes,
                            progressFraction: row.progressFraction,
                            isSelected: isSelected
                        )
                    }

                    if !desktop, let next = row.nextMilestone {
                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                            if next.isOverdue {
                                Text(verbatim: "▲")
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.caution)
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: LAATodayGoalsCopy.nextLabel)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                                .fixedSize()
                            Text(verbatim: next.title)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1)
                            if let dateLabel = next.shortDateLabel {
                                Text(verbatim: dateLabel)
                                    .laaTextStyle(.note)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .fixedSize()
                            }
                        }
                    }
                }
            }
            .padding(LAASpace.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                cardShape.fill(isSelected ? LAAColor.selectionFill : LAAColor.surface)
                    .overlay(cardShape.fill(isMutedStatus ? Color.clear : tint))
            }
            .overlay(
                cardShape
                    .strokeBorder(isSelected ? LAAColor.link.opacity(0.45) : borderColor, lineWidth: LAAStroke.rule)
                    .allowsHitTesting(false)
            )
            .contentShape(cardShape)
        }
        .buttonStyle(.plain)
        .id(Self.rowScrollID(row.id))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(goalAccessibilityLabel(row))
        .accessibilityIdentifier("laa.today.goal.\(row.id)")
    }

    private func milestoneMeter(
        nodes: [LAATodayGoalsTimelineLayout.MilestoneNode],
        progressFraction: Double,
        isSelected: Bool
    ) -> some View {
        LAAUsageMeterTrack(
            fraction: progressFraction,
            mode: .progress,
            animates: false,
            blockHeight: 5
        )
    }

    // MARK: - Anytime Strip & Folded Done Group (Routine-matching cards)

    private func anytimeSection(_ rows: [LAATodayGoalsTimelineLayout.GoalRow]) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Text(verbatim: LAATodayGoalsCopy.anytimeHeading)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .textCase(.uppercase)
                .tracking(1.3)
                .foregroundStyle(LAAColor.secondaryText)
                .padding(.bottom, LAASpace.s4)
                .accessibilityAddTraits(.isHeader)

            ForEach(rows) { row in
                tailGoalRow(row, isDone: false)
            }
        }
        .padding(.top, LAASpace.s16)
        .accessibilityIdentifier("laa.today.goals.anytime")
    }

    private func doneSection(_ rows: [LAATodayGoalsTimelineLayout.GoalRow], topGap: Bool) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Button {
                let still = reduceMotion || forceReduceMotion
                if still {
                    doneExpanded.toggle()
                } else {
                    withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: still)) {
                        doneExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: LAACopy.Today.completed)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer(minLength: LAASpace.s8)
                    Text(verbatim: "\(rows.count)")
                        .laaTextStyle(.secondary)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                    LAAIconImage(.back, size: LAAIconSize.inline)
                        .foregroundStyle(LAAColor.secondaryText)
                        .rotationEffect(.degrees(doneExpanded ? 90 : -90))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: desktop ? 32 * scale : LAAControl.IPhone.hitArea, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: doneExpanded ? LAATodayGoalsCopy.collapseLabel : LAATodayGoalsCopy.expandLabel))
            .accessibilityValue(Text(verbatim: "\(LAACopy.Today.completed) \(rows.count)"))
            .accessibilityIdentifier("laa.today.goals.done.toggle")

            if doneExpanded {
                ForEach(rows) { row in
                    tailGoalRow(row, isDone: true)
                }
            }
        }
        .padding(.top, topGap ? LAASpace.s16 : LAASpace.s8)
        .accessibilityIdentifier("laa.today.goals.done")
    }

    private func tailGoalRow(_ row: LAATodayGoalsTimelineLayout.GoalRow, isDone: Bool) -> some View {
        let isSelected = desktop && selectedDesktopGoalID == row.id
        let isMuted = isDone || row.status == .draft || row.status == .paused
        let cardShape = RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
        let barColor: Color = isDone ? LAAColor.positive : LAAColor.separator

        return Button {
            openGoal(id: row.id)
        } label: {
            HStack(alignment: .center, spacing: LAASpace.s12) {
                Rectangle()
                    .fill(barColor)
                    .frame(width: 3, height: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: row.title)
                            .laaTextStyle(.body)
                            .fontWeight(isMuted ? .regular : .medium)
                            .foregroundStyle(
                                isSelected ? LAAColor.link : (isMuted ? LAAColor.secondaryText : LAAColor.text)
                            )
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        Spacer(minLength: LAASpace.s8)
                        if isDone, let dateLabel = row.shortDateLabel {
                            Text(verbatim: dateLabel)
                                .laaTextStyle(.note)
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                        if row.totalCount > 0 {
                            Text(verbatim: "\(row.doneCount)/\(row.totalCount)")
                                .laaTextStyle(.secondary)
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                    }
                    if !isDone && row.totalCount > 0 {
                        milestoneMeter(nodes: row.milestoneNodes, progressFraction: row.progressFraction, isSelected: isSelected)
                    }
                }
            }
            .padding(LAASpace.s12)
            .frame(maxWidth: .infinity, minHeight: 48 * scale, alignment: .leading)
            .background(isSelected ? LAAColor.selectionFill : LAAColor.surface, in: cardShape)
            .overlay(
                cardShape
                    .strokeBorder(isSelected ? LAAColor.link.opacity(0.45) : LAAColor.separator, lineWidth: LAAStroke.rule)
                    .allowsHitTesting(false)
            )
            .contentShape(cardShape)
        }
        .buttonStyle(.plain)
        .id(Self.rowScrollID(row.id))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(goalAccessibilityLabel(row))
        .accessibilityIdentifier("laa.today.goal.\(row.id)")
    }

    private func openGoal(id: String) {
        guard let goal = goalsByID[id] else { return }
        if desktop {
            userClearedSelection = false
            selectedDesktopGoalID = goal.id
        } else {
            selectedPhoneGoal = goal
        }
    }

    private func goalAccessibilityLabel(_ row: LAATodayGoalsTimelineLayout.GoalRow) -> Text {
        var parts: [String] = [row.title, LAATodayGoalsCopy.statusAccessibilityLabel(row.status)]
        if let date = row.shortDateLabel {
            parts.append(date)
        }
        if row.isOverdue {
            parts.append(LAATodayGoalsCopy.overdueHeading)
        }
        if row.totalCount > 0 {
            parts.append("\(row.doneCount)/\(row.totalCount)")
        }
        return Text(verbatim: parts.joined(separator: ", "))
    }

    private var unpairedPrompt: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            Text(verbatim: LAACopy.macOffline)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: LAATodayGoalsCopy.unpairedPromptDetail(language: appLanguage.selection))
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Button(action: onConnect) { Text(verbatim: LAACopy.pairingConnect) }
                .laaGlassButton(prominent: true)
        }
        .padding(.vertical, LAASpace.s16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func stateMessage(title: String, detail: String, identifier: String, retry: Bool = false) -> some View {
        VStack(spacing: LAASpace.s12) {
            Text(verbatim: title)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
                .multilineTextAlignment(.center)
            Text(verbatim: detail)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .multilineTextAlignment(.center)
            if retry {
                Button { Task { await store.load(bridge) } } label: { Text(verbatim: LAACopy.macRefresh) }
                    .laaGlassButton()
            }
        }
        .padding(LAASpace.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Goal Detail View

private struct LAATodayGoalDetailView: View {
    let goal: LAATodayGoal
    @ObservedObject var store: LAATodayGoalsStore
    let onEdit: () -> Void
    let onDeleted: () -> Void
    let onClose: () -> Void

    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop

    @State private var showAddMilestone = false
    @State private var newMilestoneTitle = ""
    @State private var newMilestoneHasDate = false
    @State private var newMilestoneDate = Date()
    @State private var confirmDelete = false

    private var liveGoal: LAATodayGoal {
        store.visibleGoals.first { $0.id == goal.id } ?? goal
    }

    private var writable: Bool {
        store.payload?.capabilities.writable == true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s24) {
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    if let eyebrow = detailEyebrow {
                        Text(verbatim: liveGoal.overdue ? "▲ \(eyebrow)" : eyebrow)
                            .laaTextStyle(.note)
                            .fontWeight(.medium)
                            .textCase(.uppercase)
                            .tracking(1.3)
                            .monospacedDigit()
                            .foregroundStyle(liveGoal.overdue ? LAAColor.caution : LAAColor.secondaryText)
                    }
                    Text(verbatim: liveGoal.title)
                        .laaTextStyle(.heading)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: liveGoal.successCriteria)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Status & horizon quick controls
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    Text(verbatim: LAACopy.Today.status)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                    Picker(LAACopy.Today.status, selection: Binding(
                        get: { liveGoal.status ?? .adopted },
                        set: { next in
                            Task {
                                await store.update(liveGoal.id, LAATodayGoalPatch(status: next), bridge: bridge)
                            }
                        }
                    )) {
                        ForEach(LAATodayGoalStatus.allCases) { st in
                            Text(verbatim: st.title).tag(st)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!writable || store.saving)
                }

                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    detailRow(label: LAACopy.Today.targetDate,
                              value: liveGoal.targetDate ?? LAATodayGoalsCopy.noTargetSet(language: appLanguage.selection),
                              attention: liveGoal.overdue)
                    Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                    detailRow(label: LAACopy.Today.horizon,
                              value: liveGoal.horizonSource == "explicit"
                                ? (liveGoal.horizon?.title ?? LAACopy.Today.horizonAuto)
                                : "\(liveGoal.horizon?.title ?? "") (\(LAACopy.Today.horizonAuto))",
                              attention: false)
                    if let note = liveGoal.note, !note.isEmpty {
                        Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                        detailRow(label: LAACopy.Today.note, value: note, attention: false)
                    }
                }

                // Milestones
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    HStack {
                        Text(verbatim: LAACopy.Today.milestones)
                            .laaTextStyle(.section)
                            .fontWeight(.semibold)
                            .foregroundStyle(LAAColor.secondaryText)
                        Spacer(minLength: 0)
                        if writable {
                            Button { showAddMilestone = true } label: {
                                Text(verbatim: LAACopy.Today.addMilestone)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.link)
                                    .laaControlHitTarget()
                            }
                            .buttonStyle(.plain)
                            .disabled(store.saving)
                        }
                    }

                    if liveGoal.milestones.isEmpty {
                        Text(verbatim: LAATodayGoalsCopy.noMilestones(language: appLanguage.selection))
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .padding(.vertical, LAASpace.s8)
                    } else {
                        ForEach(liveGoal.milestones) { ms in
                            milestoneRow(ms)
                            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                        }
                    }
                }

                if writable {
                    HStack(spacing: LAASpace.s16) {
                        Button(action: onEdit) {
                            Text(verbatim: LAACopy.Today.edit)
                                .laaTextStyle(.body)
                                .foregroundStyle(LAAColor.link)
                                .laaControlHitTarget()
                        }
                        .buttonStyle(.plain)
                        .disabled(store.saving)

                        Spacer(minLength: 0)

                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Text(verbatim: LAACopy.Today.delete)
                                .laaTextStyle(.body)
                                .foregroundStyle(LAAColor.attention)
                                .laaControlHitTarget()
                        }
                        .buttonStyle(.plain)
                        .disabled(store.saving)
                    }
                    .padding(.top, LAASpace.s8)
                }
            }
            .padding(.horizontal, desktop ? LAASpace.s24 : LAASpacing.horizontal)
            .padding(.vertical, LAASpace.s16)
        }
        .background(LAAColor.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !desktop {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(action: onClose)
                }
            }
        }
        .confirmationDialog(
            LAATodayGoalsCopy.deleteConfirmTitle(language: appLanguage.selection),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(LAACopy.Today.delete, role: .destructive) {
                Task {
                    if await store.delete(liveGoal.id, bridge: bridge) {
                        onDeleted()
                    }
                }
            }
            Button(LAACopy.cancel, role: .cancel) {}
        } message: {
            Text(verbatim: LAATodayGoalsCopy.deleteConfirmMessage(language: appLanguage.selection))
        }
        .sheet(isPresented: $showAddMilestone) {
            NavigationStack {
                Form {
                    TextField(LAACopy.Today.title, text: $newMilestoneTitle)
                        .laaInputTextFont()
                    Toggle(LAACopy.Today.targetDate, isOn: $newMilestoneHasDate)
                        .toggleStyle(.laaLiquidGlass)
                    if newMilestoneHasDate {
                        DatePicker(LAACopy.Today.targetDate, selection: $newMilestoneDate, displayedComponents: .date)
                    }
                }
                .navigationTitle(Text(verbatim: LAACopy.Today.addMilestone))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(LAACopy.cancel) { showAddMilestone = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(LAACopy.save) {
                            let title = newMilestoneTitle
                            let dateStr = newMilestoneHasDate ? LAATodayRoutineEngine.isoDate(newMilestoneDate) : nil
                            Task {
                                if await store.addMilestone(goal: liveGoal.id, title: title, targetDate: dateStr, bridge: bridge) {
                                    newMilestoneTitle = ""
                                    newMilestoneHasDate = false
                                    showAddMilestone = false
                                }
                            }
                        }
                        .disabled(newMilestoneTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.saving)
                    }
                }
            }
            .laaSheetSize(.form)
        }
    }

    private var detailEyebrow: String? {
        var parts: [String] = []
        if let horizonTitle = liveGoal.horizon?.title {
            parts.append(horizonTitle)
        }
        if let dateLabel = LAATodayGoalsTimelineLayout.formatMonthDay(liveGoal.targetDate, locale: LAATodayMonthAccessibility.effectiveLocale(for: appLanguage.selection)) {
            parts.append(dateLabel)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func detailRow(label: String, value: String, attention: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
            Text(verbatim: label)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: LAASpace.s8)
            Text(verbatim: value)
                .laaTextStyle(.body)
                .monospacedDigit()
                .foregroundStyle(attention ? LAAColor.caution : LAAColor.text)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, LAASpace.s8)
    }

    private func milestoneRow(_ ms: LAATodayMilestone) -> some View {
        Button {
            Task { await store.setMilestone(ms.id, done: !ms.done, bridge: bridge) }
        } label: {
            HStack(spacing: LAASpace.s16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ms.title)
                        .laaTextStyle(.body)
                        .foregroundStyle(ms.done ? LAAColor.secondaryText : LAAColor.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let date = LAATodayGoalsTimelineLayout.formatMonthDay(ms.targetDate, locale: LAATodayMonthAccessibility.effectiveLocale(for: appLanguage.selection)) {
                        HStack(spacing: LAASpace.s4) {
                            if ms.overdue && !ms.done {
                                Text(verbatim: "▲")
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.caution)
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: date)
                                .laaTextStyle(.note)
                                .monospacedDigit()
                                .foregroundStyle(ms.overdue && !ms.done ? LAAColor.caution : LAAColor.secondaryText)
                        }
                    }
                }
                let circleSize: CGFloat = desktop ? (18 * LAAType.platformScale).rounded() : 18
                let checkSize: CGFloat = desktop ? (12 * LAAType.platformScale).rounded() : 12
                ZStack {
                    if ms.done {
                        Circle()
                            .fill(LAAColor.link)
                            .frame(width: circleSize, height: circleSize)
                        LAAIconImage(.check, size: checkSize)
                            .foregroundStyle(LAAColor.filledButtonText)
                    } else {
                        Circle()
                            .strokeBorder(ms.overdue ? LAAColor.caution : LAAColor.secondaryText, lineWidth: 1.5)
                            .frame(width: circleSize, height: circleSize)
                    }
                }
                .accessibilityHidden(true)
            }
            .padding(.vertical, LAASpace.s8)
            .frame(minHeight: LAASpacing.minimumRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.saving)
        .accessibilityAddTraits(ms.done ? .isSelected : [])
    }
}

// MARK: - Goal Editor Sheet

private struct LAATodayGoalEditorSheet: View {
    let existing: LAATodayGoal?
    let defaultHorizon: LAATodayGoalHorizon
    let onCreate: (LAATodayGoalDraft) async -> Bool
    let onPatch: (String, LAATodayGoalPatch) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var successCriteria: String
    @State private var hasTargetDate: Bool
    @State private var targetDate: Date
    @State private var horizonSelection: String
    @State private var status: LAATodayGoalStatus
    @State private var note: String
    @State private var submitting = false

    init(
        existing: LAATodayGoal?,
        defaultHorizon: LAATodayGoalHorizon,
        onCreate: @escaping (LAATodayGoalDraft) async -> Bool,
        onPatch: @escaping (String, LAATodayGoalPatch) async -> Bool
    ) {
        self.existing = existing
        self.defaultHorizon = defaultHorizon
        self.onCreate = onCreate
        self.onPatch = onPatch
        _title = State(initialValue: existing?.title ?? "")
        _successCriteria = State(initialValue: existing?.successCriteria ?? "")
        if let rawDate = existing?.targetDate, let parsed = LAATodayRoutineEngine.parseISODate(rawDate) {
            _hasTargetDate = State(initialValue: true)
            _targetDate = State(initialValue: parsed)
        } else {
            _hasTargetDate = State(initialValue: false)
            _targetDate = State(initialValue: Date())
        }
        if let existing {
            _horizonSelection = State(initialValue: existing.horizonSource == "explicit" ? (existing.horizon?.rawValue ?? "auto") : "auto")
        } else {
            _horizonSelection = State(initialValue: defaultHorizon.rawValue)
        }
        _status = State(initialValue: existing?.status ?? .adopted)
        _note = State(initialValue: existing?.note ?? "")
    }

    private var valid: Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = successCriteria.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.count <= 320 && !c.isEmpty && c.count <= 320
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(LAACopy.Today.title, text: $title)
                        .laaInputTextFont()
                    TextField(LAACopy.Today.successCriteria, text: $successCriteria, axis: .vertical)
                        .laaInputTextFont()
                        .lineLimit(2...4)
                }
                Section {
                    Toggle(LAACopy.Today.targetDate, isOn: $hasTargetDate)
                        .toggleStyle(.laaLiquidGlass)
                    if hasTargetDate {
                        DatePicker(LAACopy.Today.targetDate, selection: $targetDate, displayedComponents: .date)
                    }
                    Picker(LAACopy.Today.horizon, selection: $horizonSelection) {
                        Text(verbatim: LAACopy.Today.horizonAuto).tag("auto")
                        ForEach(LAATodayGoalHorizon.allCases) { h in
                            Text(verbatim: h.title).tag(h.rawValue)
                        }
                    }
                    Picker(LAACopy.Today.status, selection: $status) {
                        ForEach(existing == nil ? [.adopted, .draft, .paused] : LAATodayGoalStatus.allCases) { st in
                            Text(verbatim: st.title).tag(st)
                        }
                    }
                }
                Section {
                    TextField(LAACopy.Today.note, text: $note, axis: .vertical)
                        .laaInputTextFont()
                        .lineLimit(1...3)
                }
            }
            .navigationTitle(Text(verbatim: existing == nil ? LAACopy.Today.addGoal : LAACopy.Today.edit))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LAACopy.cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LAACopy.save) {
                        Task { await submit() }
                    }
                    .disabled(!valid || submitting)
                }
            }
        }
    }

    private func submit() async {
        submitting = true
        defer { submitting = false }
        let dateStr = hasTargetDate ? LAATodayRoutineEngine.isoDate(targetDate) : nil
        let selectedHorizon = LAATodayGoalHorizon(rawValue: horizonSelection)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        let ok: Bool
        if let existing {
            let patch = LAATodayGoalPatch(
                title: title,
                successCriteria: successCriteria,
                targetDate: .some(dateStr),
                horizon: .some(selectedHorizon),
                status: status,
                note: .some(trimmedNote.isEmpty ? nil : trimmedNote)
            )
            ok = await onPatch(existing.id, patch)
        } else {
            let draft = LAATodayGoalDraft(
                title: title,
                successCriteria: successCriteria,
                targetDate: dateStr,
                horizon: selectedHorizon,
                status: status,
                note: trimmedNote.isEmpty ? nil : trimmedNote
            )
            ok = await onCreate(draft)
        }
        if ok { dismiss() }
    }
}

// MARK: - Profit Target Sheet

private struct LAATodayProfitTargetSheet: View {
    let month: String
    let currentTargetYen: Int?
    let onSave: (String, Int?) async -> Bool

    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var yenText: String
    @State private var submitting = false

    init(month: String, currentTargetYen: Int?, onSave: @escaping (String, Int?) async -> Bool) {
        self.month = month
        self.currentTargetYen = currentTargetYen
        self.onSave = onSave
        _yenText = State(initialValue: currentTargetYen.map(String.init) ?? "")
    }

    private var parsedYen: Int? {
        let digits = yenText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "")
        if digits.isEmpty { return nil }
        guard let value = Int(digits), value >= 0 else { return nil }
        return value
    }

    private var isValidInput: Bool {
        let digits = yenText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "")
        if digits.isEmpty { return true }
        guard let value = Int(digits) else { return false }
        return value >= 0 && value <= 1_000_000_000_000
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text(verbatim: month)
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                        Spacer()
                        TextField(text: $yenText, prompt: Text(verbatim: "0")) {
                            EmptyView()
                        }
                            .laaInputTextFont()
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                    }
                } footer: {
                    Text(verbatim: LAATodayGoalsCopy.profitTargetHelp(language: appLanguage.selection))
                }
            }
            .navigationTitle(Text(verbatim: LAACopy.Today.monthlyTarget))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LAACopy.cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LAACopy.save) {
                        Task {
                            submitting = true
                            defer { submitting = false }
                            if await onSave(month, parsedYen) { dismiss() }
                        }
                    }
                    .disabled(!isValidInput || submitting)
                }
            }
        }
    }
}
#endif
