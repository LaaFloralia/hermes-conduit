#if LAA_BUILD
import SwiftUI
import LAAKit
import Combine


/// Work is one tab in the cold path. Its stores are created only when the tab
/// (or a direct work link) first asks for them, and child board updates are
/// forwarded through this one observable owner.
@MainActor private final class LAAWorkHubStorage: ObservableObject {
    private(set) var drafts: ComposerDraftStore?
    private(set) var campaigns: LAACampaignBoard?
    private(set) var proposals: LAAToolProposalBoard?
    private var cancellables: Set<AnyCancellable> = []

    init() {}

    func activateIfNeeded() {
        guard drafts == nil else { return }
        let drafts = LAAWorkDrafts.makeStore(asyncLoad: true)
        let campaigns = LAACampaignBoard()
        let proposals = LAAToolProposalBoard()
        self.drafts = drafts
        self.campaigns = campaigns
        self.proposals = proposals
        for publisher in [drafts.objectWillChange.eraseToAnyPublisher(),
                          campaigns.objectWillChange.eraseToAnyPublisher(),
                          proposals.objectWillChange.eraseToAnyPublisher()] {
            publisher.sink { [weak self] _ in
                MainActor.assumeIsolated { self?.objectWillChange.send() }
            }.store(in: &cancellables)
        }
        objectWillChange.send()
    }
}

struct LAAWorkHub: View {
    let onRequestSettings: () -> Void
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.laaMacModalPresented) private var parentMacModalPresented
    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared
    @StateObject private var storage = LAAWorkHubStorage()
    @EnvironmentObject private var usageState: LAAUsageState
    @EnvironmentObject private var decisions: LAADecisionBoard
    @State private var decisionSection: DecisionSection = .decisions
    @State private var section: Section = .projects
    @State private var showPairing = false
    @State private var usagePresentation: LAAUsagePresentation?
    @State private var createID = 0
    @State private var refreshID = 0
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.laaThemeID) private var themeID
    @Environment(\.laaPalette) private var palette
    @State private var linkedProject: String?

    /// Projects opens first: opening a project shows its requirements, done
    /// and under way, with its Sessions (owner, 2026-11-23; Sessions had
    /// opened first since 2026-11-11). The board stays beside Sessions, so
    /// what waits for the owner is one tap away.
    enum Section: String, CaseIterable, Identifiable {
        case projects, sessions, decisions, tasks
        var id: String { rawValue }
        var title: String {
            switch self {
            case .projects: String("Projects")
            case .sessions: String("Sessions")
            case .decisions: String("Decisions")
            case .tasks: String("Tasks")
            }
        }
        /// The board keeps its own list and pull to refresh; nothing to search.
        var searchable: Bool { self != .decisions }
    }

    enum DecisionSection: String, CaseIterable {
        case decisions, campaigns, proposals
        var title: String {
            switch self {
            case .decisions: Section.decisions.title
            case .campaigns: LAACampaignCopy.section
            case .proposals: LAAToolProposalCopy.section
            }
        }
        /// Proposals send no notification, so this count is how the owner notices them.
        func title(decisions: Int, campaigns: Int = 0, proposals: Int = 0) -> String {
            let number = count(decisions: decisions, campaigns: campaigns, proposals: proposals)
            return number > 0 ? "\(title) \(number)" : title
        }
        func count(decisions: Int, campaigns: Int = 0, proposals: Int = 0) -> Int {
            switch self {
            case .decisions: decisions
            case .campaigns: campaigns
            case .proposals: proposals
            }
        }
    }

    /// Which boards the Decisions section reads. The sub-tab number is the owner's
    /// only notice for proposals, so proposals are read on every Decisions page.
    static func boardReads(section: Section, page: DecisionSection) -> (campaigns: Bool, proposals: Bool) {
        guard section == .decisions else { return (false, false) }
        return (page == .campaigns, true)
    }

    nonisolated static func allowsSubTabEdgeSwipe(
        tabActive: Bool,
        desktop: Bool,
        behindSettingsCard: Bool,
        paired: Bool,
        showPairing: Bool,
        hasUsagePresentation: Bool
    ) -> Bool {
        tabActive && !desktop && !behindSettingsCard && paired && !showPairing && !hasUsagePresentation
    }

    nonisolated static func shouldPollBoards(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool,
        showPairing: Bool,
        hasUsagePresentation: Bool
    ) -> Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive,
            covered: showPairing || hasUsagePresentation
        )
    }

    nonisolated static func effectiveMacModalPresented(
        parent: Bool,
        showPairing: Bool,
        hasUsagePresentation: Bool
    ) -> Bool {
        parent || showPairing || hasUsagePresentation
    }

    private var effectiveMacModalPresented: Bool {
        Self.effectiveMacModalPresented(
            parent: parentMacModalPresented,
            showPairing: showPairing,
            hasUsagePresentation: usagePresentation != nil
        )
    }

    private func select(_ value: Section) {
        guard value != section else { return }
        searchFocused = false
        search = ""
        section = value
    }

    var body: some View {
        Group {
            if let drafts = storage.drafts,
               let campaigns = storage.campaigns, let proposals = storage.proposals {
                content(drafts: drafts, campaigns: campaigns, proposals: proposals)
            } else {
                Color.clear
            }
        }
        .onAppear { storage.activateIfNeeded() }
        .onChange(of: linkRequest.generation, initial: true) { _, _ in
            if linkRequest.url?.host == "work" { storage.activateIfNeeded() }
        }
    }

    private func content(drafts: ComposerDraftStore,
                         campaigns: LAACampaignBoard, proposals: LAAToolProposalBoard) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x4) {
            LAATabHeaderRow(title: "Work", identifier: "laa.work.title") {
                if !laaDesktop && !behindSettingsCard {
                    HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                        usageButton
                        phoneCreateButton
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            LAAGlassClusterScope(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    LAAWorkSectionSelector(selection: Binding(get: { section }, set: select),
                                           decisions: decisions.count)
                    if bridge.status == .paired && !laaDesktop && section.searchable {
                        // Unified Liquid Glass search bar matching Drive/Astrantia (owner, 2026-12-05).
                        LAASearchField(placeholder: "Search", text: $search, identifier: "laa.work.search",
                                       focus: $searchFocused, glass: true)
                            .id(section)
                    }
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            if section == .decisions {
                Self.decisionPicker(selection: $decisionSection, decisions: decisions.count,
                                    campaigns: campaigns.importantCount,
                                    proposals: proposals.openCount)
                    .padding(.horizontal, LAASpacing.horizontal)
            }
            if bridge.status != .paired { connectionState }
            else {
                sectionContent(drafts: drafts, campaigns: campaigns, proposals: proposals)
                    .environment(\.laaMacModalPresented, effectiveMacModalPresented)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.top, laaDesktop ? LAATabHeaderLayout.topInsetMac : LAATabHeaderLayout.topInsetIPhone)
        .laaSubTabEdgeSwipe(
            selection: Binding(get: { section }, set: select),
            items: Section.allCases,
            enabled: Self.allowsSubTabEdgeSwipe(
                tabActive: tabActive,
                desktop: laaDesktop,
                behindSettingsCard: behindSettingsCard,
                paired: bridge.status == .paired,
                showPairing: showPairing,
                hasUsagePresentation: usagePresentation != nil
            )
        )
        .laaTheme(themeID)
        .background(LAAColor.background.ignoresSafeArea()).foregroundStyle(LAAColor.text)
        .navigationTitle(Text(verbatim: "")).navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(laaDesktop ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if laaDesktop && !behindSettingsCard {
                LAASettingsToolbar(action: onRequestSettings)
                #if targetEnvironment(macCatalyst)
                // Separate items on Catalyst: a grouped toolbar control can collapse into a menu.
                LAAChromeToolbarItem { usageButton }
                if section == .projects {
                    LAAChromeToolbarItem {
                        LAAChromeIconButton(systemName: "plus", label: AppLocalization.string("New Project"), identifier: "work.projects.new") { createID += 1 }
                            .disabled(bridge.status != .paired)
                    }
                } else if section == .sessions {
                    LAAChromeToolbarItem {
                        LAAChromeIconButton(systemName: "plus", label: AppLocalization.string("New Session"), identifier: "work.sessions.new") { createID += 1 }
                            .disabled(bridge.status != .paired)
                    }
                } else if section == .tasks {
                    LAAChromeToolbarItem {
                        LAAChromeIconButton(systemName: "plus", label: AppLocalization.string("New Task"), identifier: "work.linear.add") { createID += 1 }
                            .disabled(bridge.status != .paired)
                    }
                }
                #endif
            }
        }
        .tint(LAAColor.link)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: linkRequest.generation, initial: true) { _, _ in
            guard linkRequest.url?.host == "work", linkRequest.claim("work.hub") != nil else { return }
            linkedProject = linkRequest.projectTarget
            if linkedProject != nil {
                section = .projects
            } else if linkRequest.proposalsLink {
                decisionSection = .proposals
                proposals.linkedID = linkRequest.proposalTarget
                select(.decisions)
            } else if linkRequest.decisionsLink {
                decisionSection = .decisions
                decisions.linkedID = linkRequest.decisionTarget
                select(.decisions)
            } else {
                select(linkRequest.sessionTarget == nil ? .tasks : .sessions)
            }
        }
        .onChange(of: bridge.revision) { _, _ in campaigns.reset(); proposals.reset() }
        .task(id: "board|\(bridge.revision)|\(shouldPollBoard)|\(section)|\(decisionSection)") {
            let reads = Self.boardReads(section: section, page: decisionSection)
            guard shouldPollBoard,
                  reads.campaigns || reads.proposals else { return }
            if section == .decisions && campaigns.phase == .idle {
                await campaigns.refreshIfStale(bridge, quiet: true)
            }
            while !Task.isCancelled {
                if reads.campaigns { await campaigns.refreshIfStale(bridge, quiet: true) }
                if reads.proposals { await proposals.refreshIfStale(bridge, quiet: true) }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
        // The gauge reads Usage's last readings; opening Work refreshes them at
        // most once a minute (the same quiet interval as opening Usage).
        .task(id: "\(bridge.revision)|\(tabActive)") {
            guard tabActive else { return }
            await usageState.refreshOnTabOpen(bridge: bridge)
        }
        #if DEBUG
        .task { await debugLaunch() }
        #endif
        .sheet(isPresented: $showPairing) {
            LAAPairingView()
                .environmentObject(bridge)
                .laaSheetSize(.form)
        }
        .sheet(item: $usagePresentation) { presentation in
            LAAUsageSheet(state: usageState, source: presentation.source).environmentObject(bridge)
        }
    }

    private var shouldPollBoard: Bool {
        Self.shouldPollBoards(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive,
            showPairing: showPairing,
            hasUsagePresentation: usagePresentation != nil
        )
    }

    private var usageButton: some View {
        LAAUsageGaugeButton(usageState: usageState, identifier: "work.usage") {
            usagePresentation = $0
        }
    }

    @ViewBuilder
    private var phoneCreateButton: some View {
        if section == .projects {
            LAAChromeIconButton(systemName: "plus", label: AppLocalization.string("New Project"), identifier: "work.projects.new") { createID += 1 }
                .disabled(bridge.status != .paired)
        } else if section == .sessions {
            LAAChromeIconButton(systemName: "plus", label: AppLocalization.string("New Session"), identifier: "work.sessions.new") { createID += 1 }
                .disabled(bridge.status != .paired)
        } else if section == .tasks {
            LAAChromeIconButton(systemName: "plus", label: AppLocalization.string("New Task"), identifier: "work.linear.add") { createID += 1 }
                .disabled(bridge.status != .paired)
        }
    }

    @ViewBuilder private func sectionContent(drafts: ComposerDraftStore,
                                             campaigns: LAACampaignBoard, proposals: LAAToolProposalBoard) -> some View {
        switch section {
        case .projects:
            if laaDesktop {
                LAAWorkDesktopProjectsView(drafts: drafts, refreshID: refreshID, linkedProject: $linkedProject,
                                           createID: createID, onCreateConsumed: { createID = 0 })
            }
            else {
                LAAWorkProjectsSection(drafts: drafts, refreshID: refreshID, query: search, linkedProject: $linkedProject,
                                       createID: createID, onCreateConsumed: { createID = 0 },
                                       scrollsInternally: true)
            }
        case .sessions:
            if laaDesktop { LAAWorkDesktopSessionsView(drafts: drafts, refreshID: refreshID, createID: createID, onCreateConsumed: { createID = 0 }) }
            else {
                LAAWorkSessionsSection(drafts: drafts, refreshID: refreshID, query: search, createID: createID, onCreateConsumed: { createID = 0 },
                                       scrollsInternally: true, onRefresh: { await decisions.load(bridge) })
            }
        case .decisions:
            switch decisionSection {
            case .decisions: LAADecisionBoardView(board: decisions, drafts: drafts)
            case .campaigns: LAACampaignBoardView(board: campaigns)
            case .proposals: LAAToolProposalBoardView(board: proposals)
            }
        case .tasks: LAALinearTasksView(drafts: drafts, query: search, createID: createID, onCreateConsumed: { createID = 0 })
        }
    }

    #if DEBUG
    // Keep SwiftUI's opaque picker/tag types inside the app module when an
    // optimized, testable iOS build links the Campaigns snapshot bundle.
    @inline(never) static func decisionPickerForSnapshot(_ page: DecisionSection) -> AnyView {
        AnyView(decisionPicker(selection: .constant(page), decisions: 0, campaigns: 0, proposals: 0))
    }
    #endif

    /// Clean internal tab bar for Decisions / Campaigns / Proposals with important-only notification badges.
    static func decisionPicker(selection: Binding<DecisionSection>, decisions: Int, campaigns: Int = 0, proposals: Int = 0) -> some View {
        LAAWorkDecisionSubTabs(selection: selection, decisions: decisions, campaigns: campaigns, proposals: proposals)
    }

    #if DEBUG
    /// Window shots without typing (scripts/laa/mac-screens.sh):
    /// `-laa-work-section tasks` opens that section, and
    /// `-LAA_UI_TEST_PAIR_CODE <code>` pairs with the local fixture. Pairing
    /// only runs with `-LAA_UI_TEST_ISOLATED_BRIDGE`, whose Keychain entry is
    /// a fresh one per launch, so it never touches a real pairing.
    @MainActor private func debugLaunch() async {
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        if let raw = value("-laa-work-section") {
            if raw == DecisionSection.campaigns.rawValue {
                section = .decisions
                decisionSection = .campaigns
            } else if raw == DecisionSection.proposals.rawValue {
                section = .decisions
                decisionSection = .proposals
            } else if let wanted = Section(rawValue: raw) { section = wanted }
        }
        guard arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE"), let code = value("-LAA_UI_TEST_PAIR_CODE"),
              bridge.status != .paired else { return }
        try? await bridge.pair(address: LAABridgeEndpoint.defaultAddress, code: code, name: "UI test")
    }
    #endif

    private var connectionState: some View {
        VStack(spacing: LAASpacing.x4) {
            Image(systemName: "desktopcomputer").font(.largeTitle).foregroundStyle(LAAColor.secondaryText)
            if bridge.status == .keychainError {
                Text(verbatim: "接続情報を読み取れません").fontWeight(.semibold)
                Text(verbatim: LAABridgeError.keychain.japaneseText)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                Button { bridge.retryReadingCredentialsIfNeeded() } label: { Text(verbatim: "もう一度読み込む") }
                    .laaGlassButton(prominent: true)
                    .accessibilityIdentifier("work.retry-credentials")
            } else {
                Text(verbatim: "Macに接続してください").fontWeight(.semibold)
                Text(verbatim: bridge.status == .revoked ? LAABridgeError.revoked.japaneseText :
                     bridge.status == .unauthorized ? "この端末の接続を確認できません。もう一度接続してください。" :
                     "接続するとタスクやセッションを確認できます。")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                Button { showPairing = true } label: { Text(verbatim: "Connect to Mac") }
                    .laaGlassButton(prominent: true)
                    .accessibilityIdentifier("work.connect")
            }
        }
        .padding(LAASpacing.horizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Clean paper-level segmented sub-tab bar inside Work › Decisions (`Decisions` | `Campaigns` | `Proposals`).
/// Matches Work's inner tab bar height (36pt iPhone / 28pt scaled Mac) with crisp opaque surface selection
/// and centered notification badges without stacking double glass layers (owner, 2026-12-07).
private struct LAAWorkDecisionSubTabs: View {
    @Binding var selection: LAAWorkHub.DecisionSection
    let decisions: Int
    let campaigns: Int
    let proposals: Int
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var selectedChip
    @State private var hovered: LAAWorkHub.DecisionSection?

    private var trackHeight: CGFloat {
        desktop ? LAATabHeaderLayout.innerTabTrackHeightMac : LAATabHeaderLayout.innerTabTrackHeightIPhone
    }
    private var pillHeight: CGFloat {
        desktop ? (22 * LAAType.platformScale) : LAATabHeaderLayout.innerTabPillHeightIPhone
    }
    private var hitHeight: CGFloat {
        desktop ? (LAAControl.Mac.hitArea * LAAType.platformScale) : LAAControl.IPhone.hitArea
    }

    var body: some View {
        let items = LAAWorkHub.DecisionSection.allCases
        let trackShape = RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
        let chipShape = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        HStack(spacing: LAASpace.s4) {
            ForEach(Array(items.enumerated()), id: \.element) { index, page in
                let isSelected = selection == page
                let badgeCount = page.count(decisions: decisions, campaigns: campaigns, proposals: proposals)
                if !desktop && index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s12)
                        .opacity(selection != page && selection != items[index - 1] ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Button {
                    if reduceMotion {
                        selection = page
                    } else {
                        withAnimation(.spring(response: LAAMotionToken.snappy.response,
                                              dampingFraction: LAAMotionToken.snappy.damping)) {
                            selection = page
                        }
                    }
                } label: {
                    HStack(alignment: .center, spacing: LAASpace.s4) {
                        Text(verbatim: page.title)
                            .laaTextStyle(.secondary)
                            .fontWeight(isSelected ? .semibold : .medium)
                            .foregroundStyle(isSelected ? LAAColor.link : LAAColor.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if badgeCount > 0 {
                            LAANotificationBadge(
                                count: badgeCount,
                                style: page == .decisions ? .prominent : .subtle,
                                size: .compact,
                                separationRing: false
                            )
                            .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, desktop ? LAASpace.s12 : LAASpace.s8)
                    .frame(maxWidth: desktop ? nil : .infinity, minHeight: pillHeight)
                    .background {
                        if isSelected {
                            chipShape
                                .fill(LAAColor.surface)
                                .overlay(chipShape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
                                .matchedGeometryEffect(id: "work.decision.subtab.chip", in: selectedChip)
                        } else if desktop && hovered == page {
                            chipShape.fill(LAAColor.surface.opacity(0.6))
                        }
                    }
                    .frame(minHeight: hitHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = page } else if hovered == page { hovered = nil }
                }
                .accessibilityLabel(Text(verbatim: page.title))
                .accessibilityValue(Text(verbatim: badgeCount > 0 ? badgeCount.formatted() : ""))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("work.decisions.tab.\(page.rawValue)")
            }
            if desktop { Spacer(minLength: 0) }
        }
        .padding(.horizontal, LAASpace.s4)
        .frame(height: typeSize.isAccessibilitySize ? nil : trackHeight)
        .background(LAAColor.subtleSurface, in: trackShape)
        .overlay(trackShape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.decisions.sections")
    }
}
#endif
