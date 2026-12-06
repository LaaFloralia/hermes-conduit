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
        defer { loading = false }
        loadsStarted += 1
        let start = loadsStarted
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
                phase = .failed(error.japaneseText)
            }
        } catch {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            phase = .failed(LAABridgeError.invalidResponse.japaneseText)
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
            let query = payload?.revision.isEmpty == false ? "?baseRevision=\(payload!.revision)" : ""
            let response: LAABridgeResponse<LAATodayGoalsPayload> = try await bridge.request(
                method: "DELETE",
                path: "/v1/owner-goals/\(id)\(query)"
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

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaPalette) private var environmentPalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedPhoneGoal: LAATodayGoal?
    @State private var selectedDesktopGoalID: String?
    @State private var showCreateSheet = false
    @State private var editingGoal: LAATodayGoal?
    @State private var showProfitTargetSheet = false
    @State private var doneExpanded = false
    @State private var isJumpBarPinned = false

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

    private var timeline: LAATodayGoalsTimelineLayout.Result {
        LAATodayGoalsTimelineLayout.layout(
            today: todayISO,
            goals: store.visibleGoals.map(\.timelineInput),
            metrics: desktop ? .mac : .phone
        )
    }

    private var selectedDesktopGoal: LAATodayGoal? {
        guard let id = selectedDesktopGoalID else { return nil }
        return goalsByID[id]
    }

    var body: some View {
        let currentTimeline = timeline
        let selectableIDs = currentTimeline.orderedGoalIDs

        Group {
            if desktop {
                LAAMacListDetail(listWidth: (520 * scale).rounded(), maxShare: 0.52) {
                    listShell(currentTimeline)
                        .padding(.horizontal, LAASpace.s16)
                        .padding(.top, LAASpace.s12)
                        .background(LAAColor.background)
                        .laaMacSectionCommands(LAAMacSectionCommands(
                            newTitle: LAACopy.Today.addGoal,
                            newShortcut: "n",
                            newModifiers: [.command, .shift],
                            canCreate: store.canCreate,
                            create: { showCreateSheet = true },
                            canReload: bridge.status == .paired && !store.loading,
                            reload: { Task { await store.load(bridge) } }
                        ))
                } detail: {
                    if let goal = selectedDesktopGoal {
                        LAATodayGoalDetailView(
                            goal: goal,
                            store: store,
                            onEdit: { editingGoal = goal },
                            onDeleted: { selectedDesktopGoalID = nil },
                            onClose: { selectedDesktopGoalID = nil }
                        )
                        .id(goal.id)
                    } else {
                        LAAMacEmptyDetail(symbol: "target", title: LAATodayGoalsCopy.chooseGoal)
                    }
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
        .onChange(of: selectableIDs, initial: true) { _, ids in
            guard desktop else { return }
            if let current = selectedDesktopGoalID, ids.contains(current) { return }
            selectedDesktopGoalID = ids.first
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
                    title: LAATodayGoalsCopy.unsupported,
                    detail: LAATodayGoalsCopy.unsupportedDetail,
                    identifier: "laa.today.goals.unsupported"
                )
            case .failed(let message) where store.payload == nil:
                stateMessage(
                    title: LAATodayGoalsCopy.loadFailed,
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
                        Text(verbatim: LAATodayGoalsCopy.readOnlyNote)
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
        }
    }

    private var emptyState: some View {
        VStack(spacing: LAASpace.s8) {
            Text(verbatim: LAACopy.Today.noGoals)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: LAATodayGoalsCopy.emptyDetail)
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
                                    .accessibilityLabel(Text(verbatim: LAATodayGoalsCopy.provisionalHint))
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
                            .accessibilityLabel(Text(verbatim: LAATodayGoalsCopy.noTargetSet))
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
            .padding(.top, LAASpace.s4)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.payload?.capabilities.writable == false)
        .accessibilityIdentifier("laa.today.goals.profit-target")
    }

    private func canonThinMeter(ratio: Double?) -> some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 0)
            let clamped = ratio.map { min(max($0, 0), 1) }
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)
                if let clamped {
                    let filled = width * clamped
                    if filled > 0 {
                        Rectangle()
                            .fill(LAAColor.link)
                            .frame(width: filled, height: LAAStroke.ruleStrong)
                    }
                    Circle()
                        .fill(LAAColor.link)
                        .frame(width: 6, height: 6)
                        .offset(x: min(max(0, filled - 3), max(0, width - 6)))
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 6)
        .accessibilityHidden(true)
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
                    if reduceMotion {
                        scrollProxy.scrollTo(anchor, anchor: .top)
                    } else {
                        withAnimation(.spring(
                            response: LAAMotionToken.snappy.response,
                            dampingFraction: LAAMotionToken.snappy.damping
                        )) {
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
        VStack(alignment: .leading, spacing: 0) {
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
            .padding(.leading, LAASpace.s8)
            .frame(minHeight: 28 * scale, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("laa.today.goals.overdue")

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let prevSelected = index > 0 && desktop && selectedDesktopGoalID == rows[index - 1].id
                    goalEntryRow(
                        row,
                        inOverdueZone: true,
                        previousWasSelected: prevSelected
                    )
                }
            }
            .background(alignment: .leading) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: max(0, gutterWidth - LAAStroke.rule))
                    LAAColor.caution.frame(width: LAAStroke.rule)
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func nowRow(dateLabel: String) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            Text(verbatim: LAACopy.Today.nowLabel)
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.link)
                .padding(.leading, LAASpace.s8)
                .padding(.bottom, LAASpace.s4)
                .frame(width: gutterWidth, alignment: .leading)

            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: dateLabel)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                    .padding(.leading, LAASpace.s8)
                    .background(LAAColor.background)
                Rectangle()
                    .fill(LAAColor.link)
                    .frame(height: LAAStroke.ruleStrong)
                    .overlay(alignment: .leading) {
                        Circle()
                            .fill(LAAColor.link)
                            .frame(width: 6, height: 6)
                            .offset(x: -4.5)
                    }
                    .accessibilityHidden(true)
            }
            .padding(.bottom, LAASpace.s8)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: 28 * scale, alignment: .bottom)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.today.goals.now")
    }

    private func bandZone(_ section: LAATodayGoalsTimelineLayout.BandSection) -> some View {
        let bandPalette = LAATodayGoalBandPalette.resolve(section.band, palette: activePalette)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(verbatim: LAATodayGoalsCopy.bandTitle(section.band))
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .padding(.leading, LAASpace.s8)
                    .padding(.top, LAASpace.s4)
                    .frame(width: gutterWidth, alignment: .leading)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 28 * scale, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .id(bandAnchorID(section.band))

            ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, item in
                switch item {
                case .tick(let tick):
                    tickRow(tick)
                case .goal(let row):
                    let prevSelected: Bool = {
                        guard desktop, index > 0, case .goal(let previous) = section.rows[index - 1] else {
                            return false
                        }
                        return selectedDesktopGoalID == previous.id
                    }()
                    goalEntryRow(
                        row,
                        inOverdueZone: false,
                        previousWasSelected: prevSelected
                    )
                case .overdueHeader, .nowMarker, .bandHeader:
                    EmptyView()
                }
            }
        }
        .background(alignment: .leading) {
            HStack(spacing: 0) {
                bandPalette.tint
                    .frame(width: max(0, gutterWidth - axisBarWidth))
                bandPalette.bar
                    .frame(width: axisBarWidth)
            }
            .accessibilityHidden(true)
        }
        .accessibilityIdentifier("laa.today.goals.band.\(section.band.rawValue)")
    }

    private func tickRow(_ tick: LAATodayGoalsTimelineLayout.TickRow) -> some View {
        HStack(alignment: .center, spacing: 0) {
            HStack(spacing: 2) {
                Text(verbatim: tick.label)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .padding(.leading, LAASpace.s8)
                Spacer(minLength: 2)
                Rectangle()
                    .fill(LAAColor.secondaryText)
                    .frame(width: 8, height: LAAStroke.rule)
                    .padding(.trailing, axisBarWidth)
                    .accessibilityHidden(true)
            }
            .frame(width: gutterWidth, alignment: .leading)

            Spacer(minLength: 0)
        }
        .frame(minHeight: 20 * scale, alignment: .center)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Goal Entry Row (SPEC.md section E)

    private func goalEntryRow(
        _ row: LAATodayGoalsTimelineLayout.GoalRow,
        inOverdueZone: Bool,
        previousWasSelected: Bool
    ) -> some View {
        let isSelected = desktop && selectedDesktopGoalID == row.id
        let isMutedStatus = row.status == .draft || row.status == .paused
        let showTopRule = row.showsTopRule && !isSelected && !previousWasSelected
        let nodeOffsetX: CGFloat = inOverdueZone ? 3.5 : 2.5

        return Button {
            openGoal(id: row.id)
        } label: {
            HStack(alignment: .top, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    Text(verbatim: row.shortDateLabel ?? "")
                        .laaTextStyle(.note)
                        .fontWeight(row.isOverdue ? .semibold : .regular)
                        .monospacedDigit()
                        .foregroundStyle(row.isOverdue ? LAAColor.caution : LAAColor.secondaryText)
                        .padding(.leading, LAASpace.s8)
                        .padding(.top, LAASpace.s12 + 2)
                }
                .frame(width: gutterWidth, alignment: .topLeading)
                .overlay(alignment: .topTrailing) {
                    axisStatusNode(row.status)
                        .offset(x: nodeOffsetX, y: LAASpace.s12 + (desktop ? 7 : 6))
                }

                Spacer().frame(width: axisToContentGap)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                        Text(verbatim: row.title)
                            .laaTextStyle(.body)
                            .fontWeight(isMutedStatus ? .regular : .medium)
                            .foregroundStyle(
                                isSelected ? LAAColor.link : (isMutedStatus ? LAAColor.secondaryText : LAAColor.text)
                            )
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: LAASpace.s8)

                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                            if let explicitBand = row.explicitHorizonTag {
                                Text(verbatim: LAATodayGoalsCopy.bandTitle(explicitBand))
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(isSelected ? LAAColor.text : LAAColor.secondaryText)
                            }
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
                                        .foregroundStyle(isSelected ? LAAColor.text : LAAColor.secondaryText)
                                }
                            }
                        }
                        .fixedSize()
                    }

                    if row.totalCount > 0 {
                        milestoneMeter(
                            nodes: row.milestoneNodes,
                            progressFraction: row.progressFraction,
                            isSelected: isSelected
                        )
                        .padding(.top, LAASpace.s8)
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
                        .padding(.top, LAASpace.s8)
                    }
                }
                .padding(.vertical, LAASpace.s12)
                .padding(.leading, desktop ? LAASpace.s8 : 0)
                .padding(.trailing, desktop ? LAASpace.s12 : 0)
                .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                            .fill(LAAColor.selectionFill)
                    }
                }
                .overlay(alignment: .top) {
                    if showTopRule {
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(height: LAAStroke.rule)
                            .accessibilityHidden(true)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(goalAccessibilityLabel(row))
        .accessibilityIdentifier("laa.today.goal.\(row.id)")
    }

    @ViewBuilder
    private func axisStatusNode(_ status: LAATodayGoalsTimelineStatus) -> some View {
        switch status {
        case .adopted:
            Circle()
                .fill(LAAColor.text)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        case .draft:
            Circle()
                .fill(LAAColor.background)
                .overlay(Circle().strokeBorder(LAAColor.secondaryText, lineWidth: 1.5))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        case .paused:
            Rectangle()
                .fill(LAAColor.background)
                .overlay(Rectangle().strokeBorder(LAAColor.secondaryText, lineWidth: 1.5))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        case .completed:
            Circle()
                .fill(LAAColor.secondaryText)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
    }

    private func milestoneMeter(
        nodes: [LAATodayGoalsTimelineLayout.MilestoneNode],
        progressFraction: Double,
        isSelected: Bool
    ) -> some View {
        let clampedProgress = min(max(progressFraction, 0), 1)
        let ringFill = isSelected ? LAAColor.selectionFill : LAAColor.background
        let openStroke = isSelected ? LAAColor.text : LAAColor.secondaryText

        return GeometryReader { proxy in
            let width = max(proxy.size.width, 0)
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)

                if clampedProgress > 0 {
                    Rectangle()
                        .fill(LAAColor.link)
                        .frame(width: width * clampedProgress, height: LAAStroke.ruleStrong)
                }

                ForEach(nodes) { node in
                    let rawX = width * node.fraction - 3
                    let clampedX = min(max(0, rawX), max(0, width - 6))
                    milestoneNodeView(state: node.state, ringFill: ringFill, openStroke: openStroke)
                        .offset(x: clampedX)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func milestoneNodeView(
        state: LAATodayGoalsTimelineLayout.MilestoneNodeState,
        ringFill: Color,
        openStroke: Color
    ) -> some View {
        switch state {
        case .done:
            Circle()
                .fill(LAAColor.link)
                .frame(width: 6, height: 6)
        case .open:
            Circle()
                .fill(ringFill)
                .overlay(Circle().strokeBorder(openStroke, lineWidth: 1.5))
                .frame(width: 6, height: 6)
        case .overdue:
            Circle()
                .fill(ringFill)
                .overlay(Circle().strokeBorder(LAAColor.caution, lineWidth: 1.5))
                .frame(width: 6, height: 6)
        }
    }

    // MARK: - Anytime Strip & Folded Done Group (SPEC.md section E)

    private func anytimeSection(_ rows: [LAATodayGoalsTimelineLayout.GoalRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: LAATodayGoalsCopy.anytimeHeading)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .textCase(.uppercase)
                .tracking(1.3)
                .foregroundStyle(LAAColor.secondaryText)
                .padding(.bottom, LAASpace.s8)
                .accessibilityAddTraits(.isHeader)

            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)

            ForEach(rows) { row in
                tailGoalRow(row, isDone: false)
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)
                    .accessibilityHidden(true)
            }
        }
        .padding(.top, LAASpace.s16)
        .accessibilityIdentifier("laa.today.goals.anytime")
    }

    private func doneSection(_ rows: [LAATodayGoalsTimelineLayout.GoalRow], topGap: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    doneExpanded.toggle()
                } else {
                    withAnimation(.spring(
                        response: LAAMotionToken.snappy.response,
                        dampingFraction: LAAMotionToken.snappy.damping
                    )) {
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

            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)

            if doneExpanded {
                ForEach(rows) { row in
                    tailGoalRow(row, isDone: true)
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(height: LAAStroke.rule)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.top, topGap ? LAASpace.s16 : 0)
        .accessibilityIdentifier("laa.today.goals.done")
    }

    private func tailGoalRow(_ row: LAATodayGoalsTimelineLayout.GoalRow, isDone: Bool) -> some View {
        let isSelected = desktop && selectedDesktopGoalID == row.id
        let isMuted = isDone || row.status == .draft || row.status == .paused
        let symbol: String = {
            switch row.status {
            case .adopted: "●"
            case .draft: "○"
            case .paused: "□"
            case .completed: "✓"
            }
        }()

        return Button {
            openGoal(id: row.id)
        } label: {
            HStack(spacing: LAASpace.s12) {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: symbol)
                        .laaTextStyle(.note)
                        .foregroundStyle(isSelected ? LAAColor.text : LAAColor.secondaryText)
                        .accessibilityHidden(true)
                    Text(verbatim: row.title)
                        .laaTextStyle(.body)
                        .foregroundStyle(
                            isSelected ? LAAColor.link : (isMuted ? LAAColor.secondaryText : LAAColor.text)
                        )
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                Spacer(minLength: LAASpace.s8)
                HStack(spacing: LAASpace.s8) {
                    if isDone, let dateLabel = row.shortDateLabel {
                        Text(verbatim: dateLabel)
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? LAAColor.text : LAAColor.secondaryText)
                    }
                    if row.totalCount > 0 {
                        Text(verbatim: "\(row.doneCount)/\(row.totalCount)")
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? LAAColor.text : LAAColor.secondaryText)
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, desktop ? LAASpace.s8 : 0)
            .frame(maxWidth: .infinity, minHeight: desktop ? 32 * scale : LAAControl.IPhone.hitArea, alignment: .leading)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                        .fill(LAAColor.selectionFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(goalAccessibilityLabel(row))
        .accessibilityIdentifier("laa.today.goal.\(row.id)")
    }

    private func openGoal(id: String) {
        guard let goal = goalsByID[id] else { return }
        if desktop {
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
            Text(verbatim: "設定からMacに接続してください")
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
                              value: liveGoal.targetDate ?? LAATodayGoalsCopy.noTargetSet,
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
                            }
                            .buttonStyle(.plain)
                            .disabled(store.saving)
                        }
                    }

                    if liveGoal.milestones.isEmpty {
                        Text(verbatim: LAATodayGoalsCopy.noMilestones)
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
            LAATodayGoalsCopy.deleteConfirmTitle,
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
            Text(verbatim: LAATodayGoalsCopy.deleteConfirmMessage)
        }
        .sheet(isPresented: $showAddMilestone) {
            NavigationStack {
                Form {
                    TextField(LAACopy.Today.title, text: $newMilestoneTitle)
                    Toggle(LAACopy.Today.targetDate, isOn: $newMilestoneHasDate)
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
        if let dateLabel = LAATodayGoalsTimelineLayout.formatMonthDay(liveGoal.targetDate) {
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
                    if let date = LAATodayGoalsTimelineLayout.formatMonthDay(ms.targetDate) {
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
                    TextField(LAACopy.Today.successCriteria, text: $successCriteria, axis: .vertical)
                        .lineLimit(2...4)
                }
                Section {
                    Toggle(LAACopy.Today.targetDate, isOn: $hasTargetDate)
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
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                    }
                } footer: {
                    Text(verbatim: LAATodayGoalsCopy.profitTargetHelp)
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
