#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAFocusRefreshKey: Equatable, Sendable {
    let active: Bool
    let section: LAAFocusSection
    let bridgeRevision: Int
}

/// Primary Focus destination: hosts `Goals` (`/v1/owner-goals`) and `Align` (`/v1/owner-alignment`)
/// with their existing editing, provenance, and Bridge contracts intact.
struct LAAFocusView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaTabBarVisible) private var tabBarVisible
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.laaMacModalPresented) private var parentMacModalPresented
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared

    @State private var section: LAAFocusSection
    @StateObject private var goals: LAATodayGoalsStore
    @StateObject private var alignment: LAATodayAlignmentStore
    @State private var showPairing = false
    @State private var goalsCreateID = 0
    @State private var alignmentCreateID = 0
    private let automaticallyRefresh: Bool
    private let onSectionChange: ((LAAFocusSection) -> Void)?
    private let onAlignmentCategoryChange: ((LAATodayAlignmentCategory) -> Void)?
    let onRequestSettings: () -> Void

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    nonisolated static func allowsSubTabEdgeSwipe(
        tabActive: Bool,
        desktop: Bool,
        behindSettingsCard: Bool,
        showPairing: Bool
    ) -> Bool {
        tabActive && !desktop && !behindSettingsCard && !showPairing
    }

    private var canRefresh: Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive
        )
    }

    private var refreshKey: LAAFocusRefreshKey {
        LAAFocusRefreshKey(active: canRefresh, section: section, bridgeRevision: bridge.revision)
    }

    @MainActor init(
        onRequestSettings: @escaping () -> Void,
        initialSection: LAAFocusSection? = nil,
        initialAlignmentCategory: LAATodayAlignmentCategory = .plan,
        onSectionChange: ((LAAFocusSection) -> Void)? = nil,
        onAlignmentCategoryChange: ((LAATodayAlignmentCategory) -> Void)? = nil
    ) {
        self.onRequestSettings = onRequestSettings
        self.onSectionChange = onSectionChange
        self.onAlignmentCategoryChange = onAlignmentCategoryChange
        let alignmentStore: LAATodayAlignmentStore
        let goalsStore: LAATodayGoalsStore
        #if DEBUG
        let useFixture = ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_FOCUS_FIXTURE")
        self.automaticallyRefresh = !useFixture
        _section = State(initialValue: initialSection ?? LAAFocusSection.launched ?? .goals)
        goalsStore = useFixture ? Self.debugGoalsFixture() : LAATodayGoalsStore()
        alignmentStore = useFixture ? Self.debugAlignmentFixture() : LAATodayAlignmentStore()
        #else
        self.automaticallyRefresh = true
        _section = State(initialValue: initialSection ?? .goals)
        goalsStore = LAATodayGoalsStore()
        alignmentStore = LAATodayAlignmentStore()
        #endif
        alignmentStore.selectedCategory = initialAlignmentCategory
        _goals = StateObject(wrappedValue: goalsStore)
        _alignment = StateObject(wrappedValue: alignmentStore)
    }

    #if DEBUG
    @MainActor init(
        section: LAAFocusSection = .goals,
        goalsSnapshot: LAATodayGoalsStore? = nil,
        alignmentSnapshot: LAATodayAlignmentStore? = nil
    ) {
        onRequestSettings = {}
        onSectionChange = nil
        onAlignmentCategoryChange = nil
        automaticallyRefresh = false
        _section = State(initialValue: section)
        _goals = StateObject(wrappedValue: goalsSnapshot ?? LAATodayGoalsStore())
        _alignment = StateObject(wrappedValue: alignmentSnapshot ?? LAATodayAlignmentStore())
    }
    #endif

    var body: some View {
        Group {
            if laaDesktop { desktopBody } else { phoneBody }
        }
        .environment(\.laaMacModalPresented, parentMacModalPresented || showPairing)
        .laaSubTabEdgeSwipe(
            selection: $section,
            items: LAAFocusSection.allCases,
            enabled: Self.allowsSubTabEdgeSwipe(
                tabActive: tabActive,
                desktop: laaDesktop,
                behindSettingsCard: behindSettingsCard,
                showPairing: showPairing
            )
        )
        .background(LAAColor.background)
        .environment(\.locale, LAADateText.locale)
        .navigationTitle(Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(laaDesktop ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if laaDesktop { toolbarContent }
        }
        .sheet(isPresented: $showPairing) { LAAPairingView().environmentObject(bridge) }
        .onChange(of: section) { _, next in
            onSectionChange?(next)
        }
        .onChange(of: alignment.selectedCategory) { _, next in
            onAlignmentCategoryChange?(next)
        }
        .onChange(of: linkRequest.generation, initial: true) { _, _ in
            guard let url = linkRequest.url,
                  let routed = LAAFocusSection.section(for: url),
                  linkRequest.claim("focus.view") != nil else { return }
            section = routed
            if routed == .alignment, let category = LAATodayAlignmentCategory.category(for: url) {
                alignment.selectedCategory = category
            }
        }
        .refreshable { await refresh() }
        .task(id: refreshKey) {
            #if DEBUG
            await debugLaunch()
            #endif
            guard canRefresh else { return }
            await refresh()
        }
    }

    // MARK: - Unified Chrome Toolbar (Doc+ Ratio, Separate Items on Catalyst)

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if !behindSettingsCard {
            LAASettingsToolbar(action: onRequestSettings)
            #if targetEnvironment(macCatalyst)
            LAAChromeToolbarItem { primaryCreateButton }
            #else
            LAAChromeToolbarItem { primaryCreateButton.fixedSize() }
            #endif
        }
    }

    @ViewBuilder
    private var primaryCreateButton: some View {
        switch section {
        case .goals:
            LAAChromeIconButton(icon: .new, label: LAACopy.Focus.addGoal, identifier: "laa.today.goals.create") {
                goalsCreateID += 1
            }
            .disabled(!goals.canCreate)
        case .alignment:
            LAAChromeIconButton(icon: .new, label: LAACopy.Focus.addAlignment, identifier: "laa.today.alignment.create") {
                alignmentCreateID += 1
            }
            .disabled(!alignment.canCreate)
        }
    }

    // MARK: - iPhone Layout

    private var phoneBody: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            LAAGlassClusterScope(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    LAATabHeaderRow(title: LAACopy.tabTitle(.focus), identifier: "laa.focus.title") {
                        if !behindSettingsCard {
                            primaryCreateButton
                                .fixedSize()
                        }
                    }
                    LAAFocusSectionSelector(selection: $section)
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, LAATabHeaderLayout.topInsetIPhone)

            Group {
                switch section {
                case .goals:
                    LAATodayGoalsView(
                        store: goals,
                        createID: goalsCreateID,
                        onCreateConsumed: { goalsCreateID = 0 },
                        onConnect: { showPairing = true }
                    )
                    .padding(.horizontal, LAASpacing.horizontal)
                case .alignment:
                    LAATodayAlignmentView(
                        store: alignment,
                        createID: alignmentCreateID,
                        onCreateConsumed: { alignmentCreateID = 0 },
                        onConnect: { showPairing = true },
                        onOpenRoutine: openRoutine,
                        onOpenGoals: openGoals
                    )
                    .padding(.horizontal, LAASpacing.horizontal)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .laaTabBarClearance(tabBarVisible)
    }

    // MARK: - Mac Desktop Layout

    private var desktopBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: LAASpace.s12) {
                LAATabHeaderRow(title: LAACopy.tabTitle(.focus), identifier: "laa.focus.title")
                LAAFocusSectionSelector(selection: $section)
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, LAATabHeaderLayout.topInsetMac)
            .padding(.bottom, LAASpace.s12)

            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)

            switch section {
            case .goals:
                LAATodayGoalsView(
                    store: goals,
                    createID: goalsCreateID,
                    onCreateConsumed: { goalsCreateID = 0 },
                    onConnect: { showPairing = true }
                )
            case .alignment:
                LAATodayAlignmentView(
                    store: alignment,
                    createID: alignmentCreateID,
                    onCreateConsumed: { alignmentCreateID = 0 },
                    onConnect: { showPairing = true },
                    onOpenRoutine: openRoutine,
                    onOpenGoals: openGoals
                )
            }
        }
        .background(LAAColor.background)
        .accessibilityIdentifier("laa.focus.desktop")
    }

    // MARK: - Actions & Refresh

    private func openRoutine() {
        if let url = URL(string: "laa://today/routine") {
            _ = LAAWorkLinkRequest.shared.open(url)
        }
    }

    private func openGoals() {
        LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
            section = .goals
        }
    }

    private func refresh() async {
        guard automaticallyRefresh else { return }
        switch section {
        case .goals:
            await goals.load(bridge)
        case .alignment:
            await alignment.load(bridge)
        }
    }

    #if DEBUG
    @MainActor private func debugLaunch() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE"),
              let index = arguments.firstIndex(of: "-LAA_UI_TEST_PAIR_CODE"),
              arguments.indices.contains(index + 1),
              bridge.status != .paired else { return }
        let code = arguments[index + 1]
        try? await bridge.pair(address: LAABridgeEndpoint.defaultAddress, code: code, name: "Focus UI fixture")
    }

    @MainActor static func debugGoalsFixture() -> LAATodayGoalsStore {
        let store = LAATodayGoalsStore()
        store.setForTesting(
            LAATodayGoalsPayload(
                revision: "rev-focus-fixture",
                profitTarget: .init(month: "2026-12", targetYen: 300_000, realizedYen: 186_000, realizedState: "provisional"),
                goals: [
                    LAATodayGoal(
                        id: "g-short-release",
                        title: "Hortensiaの刷新を配信",
                        successCriteria: "iPhoneの配信版とMacの導入版が同じ内容で届き、照合の記録が残っている。",
                        targetDate: "2026-12-31",
                        status: .adopted,
                        horizon: .short,
                        horizonSource: "explicit",
                        overdue: false,
                        progress: .init(done: 3, total: 5),
                        milestones: [
                            .init(id: "m-1", title: "要件を確定する", targetDate: "2026-12-01", done: true, overdue: false),
                            .init(id: "m-2", title: "TestFlightへ配信", targetDate: "2026-12-26", done: false, overdue: false),
                        ]
                    ),
                    LAATodayGoal(
                        id: "g-mid-site",
                        title: "会社サイトの全面更新",
                        successCriteria: "新デザイン基準で全ページを公開し、主要導線の計測が動く。",
                        targetDate: "2027-06-30",
                        status: .adopted,
                        horizon: .mid,
                        horizonSource: "derived",
                        overdue: false,
                        milestones: []
                    ),
                ],
                capabilities: .init(writable: true, reason: nil)
            ),
            phase: .loaded
        )
        return store
    }

    @MainActor static func debugAlignmentFixture() -> LAATodayAlignmentStore {
        let store = LAATodayAlignmentStore()
        store.setForTesting(
            LAATodayAlignmentPayload(
                schema: "laa.owner-alignment.v1",
                revision: "aln-focus-fixture",
                updatedAt: "2026-12-18T00:00:00Z",
                today: "2026-12-18",
                capabilities: .init(writable: true, brainSync: true),
                summary: .init(total: 4, adopted: 3, draft: 1, completed: 0),
                categories: [
                    LAATodayAlignmentCategoryMeta(
                        id: "plan", titleJa: "計画", subtitleJa: "時系列で進めるやること", shortEn: "Plan",
                        notePath: "Personal/計画.md", noteStatus: "adopted", lastConfirmedAt: "2026-12-18",
                        counts: .init(total: 1, adopted: 1, draft: 0, paused: 0, completed: 0)
                    ),
                    LAATodayAlignmentCategoryMeta(
                        id: "routine", titleJa: "ルーティン", subtitleJa: "日々の習慣と行動リズム", shortEn: "Routine",
                        notePath: "Personal/習慣.md", noteStatus: "adopted", lastConfirmedAt: "2026-12-18",
                        counts: .init(total: 1, adopted: 1, draft: 0, paused: 0, completed: 0)
                    ),
                    LAATodayAlignmentCategoryMeta(
                        id: "goal", titleJa: "目標", subtitleJa: "到達点と達成条件", shortEn: "Goal",
                        notePath: "Personal/目標.md", noteStatus: "adopted", lastConfirmedAt: "2026-12-18",
                        counts: .init(total: 1, adopted: 1, draft: 0, paused: 0, completed: 0)
                    ),
                    LAATodayAlignmentCategoryMeta(
                        id: "principle", titleJa: "原則", subtitleJa: "判断基準と価値観", shortEn: "Principle",
                        notePath: "Personal/原則.md", noteStatus: "draft", lastConfirmedAt: nil,
                        counts: .init(total: 1, adopted: 0, draft: 1, paused: 0, completed: 0)
                    ),
                ],
                items: [
                    LAATodayAlignmentItem(
                        id: "aln_fixture_plan",
                        category: .plan,
                        titleJa: "情報設計の単一窓口を保つ",
                        bodyJa: "日々の実行はPlan、長期の方向性はFocusへ分ける。",
                        status: .adopted,
                        targetDate: "2026-12-25",
                        timeframeJa: "2026年12月",
                        order: 10,
                        sourceNote: "Personal/計画.md",
                        origin: .alignment,
                        editable: true
                    ),
                    LAATodayAlignmentItem(
                        id: "aln_fixture_routine",
                        category: .routine,
                        titleJa: "朝の準備を整える",
                        bodyJa: "編集はPlan › Routine正本で行う。",
                        status: .adopted,
                        timeframeJa: "平日",
                        order: 10,
                        origin: .habits,
                        editable: false
                    ),
                    LAATodayAlignmentItem(
                        id: "aln_fixture_goal",
                        category: .goal,
                        titleJa: "Hortensiaの刷新を配信",
                        bodyJa: "編集はFocus › Goals正本で行う。",
                        status: .adopted,
                        targetDate: "2026-12-31",
                        timeframeJa: "短期",
                        order: 10,
                        origin: .planYAML,
                        editable: false
                    ),
                    LAATodayAlignmentItem(
                        id: "aln_fixture_principle",
                        category: .principle,
                        titleJa: "迷ったら削る",
                        bodyJa: "二重の管理面を作らず、紙と罫線で静かに組む。",
                        status: .draft,
                        order: 10,
                        origin: .brainDraft,
                        editable: true
                    ),
                ]
            ),
            phase: .loaded
        )
        return store
    }
    #endif
}
#endif
