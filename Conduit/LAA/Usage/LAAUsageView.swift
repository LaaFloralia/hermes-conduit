#if LAA_BUILD
import SwiftUI
import Combine
import LAAKit

extension LAACopy {
    enum Usage {
        static let expires = "Expires"
        static let lapsed = "Expired"
        static let stale = "Stale"
        static let lowestWeekly = "Lowest weekly allowance"
        static let inUse = "Active"
        static let inUse3p = "3p Active"
        static let expanded = "Expanded"
        static let collapsed = "Collapsed"
        static let accounts = "Accounts"
        static let updated = "Updated"
    }
}

/// The refresh glyph, turning while a read is in flight (still with Reduce
/// Motion, where it stays put and only the label changes).
struct LAARefreshGlyph: View {
    let spinning: Bool
    var size: CGFloat = LAAIconSize.inline * LAAType.platformScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double = 0

    var body: some View {
        LAASymbol("arrow.clockwise")
            .font(.system(size: size, weight: .regular))
            .rotationEffect(.degrees(angle))
            .onChange(of: spinning, initial: true) { _, now in
                guard now, !reduceMotion else {
                    withAnimation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion)) { angle = 0 }
                    return
                }
                angle = 0
                withAnimation(.linear(duration: LAAMotionToken.gentle * 3).repeatForever(autoreverses: false)) { angle = 360 }
            }
    }
}

/// Capture the actual gauge at the tap. Widget opens have no on-screen source. The system owns
/// the interactive zoom, including interruption and swipe-to-dismiss; there is no snapshot overlay.
struct LAAUsagePresentation: Identifiable {
    static let gaugeID = "laa.usage.gauge"
    let source: Namespace.ID?
    var id: Namespace.ID? { source }
}

struct LAAUsageSheet: View {
    let state: LAAUsageState
    let source: Namespace.ID?

    var body: some View {
        let page = NavigationStack {
            LAAUsageView(state: state, isModalSheet: true).modifier(LAAUsageSheetClose())
        }
        .presentationDragIndicator(.visible)
        if #available(iOS 18, *), let source {
            page.navigationTransition(.zoom(sourceID: LAAUsagePresentation.gaugeID, in: source))
        } else {
            page
        }
    }
}

struct LAAUsageSheetClose: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.toolbar {
            LAAChromeToolbarItem(placement: .cancellationAction) {
                LAACloseButton { dismiss() }
                    .accessibilityIdentifier("laa.usage.close")
            }
        }
    }
}

/// A standalone screen: refreshing never replaces an observation with a loader.
struct LAAUsageView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaThemeID) private var themeID
    private let locale = LAADateText.locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var state: LAAUsageState
    @State private var priorities: [String: LAAUsagePriority] = [:]
    @State private var pendingProvider: String?
    @State private var priorityError: String?
    @State private var showPairing = false
    @State private var evaluatedAt = Date()
    @State private var showingHistory = false
    @State private var historyInterval = LAATokenHistory.Interval.month
    @State private var selectedFlowNode: LAAUsageRoutingNodeID?
    @StateObject private var history: LAATokenHistoryState
    private var syncing: Bool { showingHistory ? history.refreshing : state.isRefreshing }
    /// Cards the owner opened (`provider.google-ai-pro`, `provider.muse`,
    /// `provider.google-ai-ultra-others`, `provider.google-ai-ultra2-others`),
    /// kept across launches.
    @AppStorage("laa.usage.expandedGroups") private var expandedGroups = ""
    /// AI Ultra (Others) cards the owner closed. These cards open by default so
    /// Flow, Flow Music and Colab of every Ultra account are on screen at once
    /// (owner 2026-12-11: 「flowとかUltra2はusageにない」 — closed, they read as missing).
    @AppStorage("laa.usage.collapsedGroups") private var collapsedGroups = ""
    /// Held/cancelling services disclosure at the bottom of Usage: always
    /// collapsed by default on open (owner, 2026-12-05).
    @State private var showOnHold: Bool
    private let automaticallyRefresh: Bool
    private let isModalSheet: Bool

    init(state: LAAUsageState, isModalSheet: Bool = false) {
        automaticallyRefresh = true
        self.isModalSheet = isModalSheet
        _state = ObservedObject(wrappedValue: state)
        _history = StateObject(wrappedValue: LAATokenHistoryState())
        _showOnHold = State(initialValue: false)
    }

    #if DEBUG
    init(snapshotState: LAAUsageState, snapshotHistory: LAATokenHistory? = nil,
         snapshotDate: Date? = nil, isModalSheet: Bool = false, onHoldInitiallyExpanded: Bool = false,
         snapshotPriorities: [String: LAAUsagePriority] = [:]) {
        automaticallyRefresh = false
        self.isModalSheet = isModalSheet
        _state = ObservedObject(wrappedValue: snapshotState)
        _history = StateObject(wrappedValue: LAATokenHistoryState(snapshot: snapshotHistory))
        _evaluatedAt = State(initialValue: snapshotDate ?? Date())
        _showOnHold = State(initialValue: onHoldInitiallyExpanded)
        _priorities = State(initialValue: snapshotPriorities)
    }
    #endif

    private var shouldTickClock: Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: isModalSheet ? true : tabActive
        )
    }

    private var shouldPoll: Bool {
        Self.shouldPoll(
            automaticallyRefresh: automaticallyRefresh,
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: isModalSheet ? true : tabActive
        )
    }

    static func shouldPoll(
        automaticallyRefresh: Bool,
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool = true
    ) -> Bool {
        automaticallyRefresh && LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive
        )
    }

    var body: some View {
        usageScrollView
        .laaTheme(themeID)
        .background(LAAColor.background.ignoresSafeArea())
        .tint(LAAColor.link)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .laaMacSectionCommands(LAAMacSectionCommands(
            canCreate: false,
            canReload: bridge.status == .paired && !syncing,
            reload: { Task { await refresh() } }
        ), enabled: laaDesktop && !isModalSheet)
        .sheet(isPresented: $showPairing) {
            LAAPairingView().environmentObject(bridge).laaSheetSize(.form)
        }
        .task(id: "\(bridge.revision)|\(shouldPoll)|\(state.usage.fetchedAt?.timeIntervalSince1970 ?? 0)") {
            guard shouldPoll, pendingProvider == nil else { return }
            do {
                let value: [String: LAAUsagePriority] = try await bridge.read("/v1/usage/priority")
                guard !Task.isCancelled, pendingProvider == nil else { return }
                priorities = value
                priorityError = nil
            } catch {
                if !Task.isCancelled && pendingProvider == nil {
                    priorities = [:]
                    priorityError = "優先アカウントを読み込めませんでした。同期して再試行してください。"
                }
            }
        }
        .task(id: shouldTickClock) {
            guard shouldTickClock else { return }
            evaluatedAt = Date()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard !Task.isCancelled else { return }
                evaluatedAt = Date()
            }
        }
        .onChange(of: state.updatedAt) { _, _ in evaluatedAt = Date() }
        .onAppear { if automaticallyRefresh { state.setPresented(true) } }
        .onDisappear { if automaticallyRefresh { state.setPresented(false) } }
        .task(id: "\(bridge.revision)|\(shouldPoll)") {
            guard shouldPoll else { return }
            evaluatedAt = Date()
            await state.refreshWhileVisible(bridge: bridge)
        }
        .task(id: "\(bridge.revision)|\(shouldPoll)|\(showingHistory)") {
            guard shouldPoll, showingHistory else { return }
            await refreshHistoryLoop()
        }
        .accessibilityIdentifier(laaDesktop ? "laa.usage.desktop" : "laa.usage")
    }

    /// Modal Usage sheets omit `.refreshable` so top-to-bottom drag at scroll top
    /// immediately dismisses the sheet on iPhone instead of triggering pull-to-refresh;
    /// the header's Sync button remains one tap away.
    @ViewBuilder private var usageScrollView: some View {
        let base = ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x5) {
                header
                if bridge.status != .paired {
                    connection
                } else {
                    LAAUsageTabs(showingHistory: $showingHistory)
                    if showingHistory {
                        LAATokenHeroCard(
                            history: history,
                            evaluatedAt: evaluatedAt,
                            showingHistory: $showingHistory,
                            selectedInterval: $historyInterval
                        )
                        LAATokenHistoryView(history: history, interval: $historyInterval, showsHeaderSummary: false)
                    } else {
                        feedError
                        if state.usage.value != nil {
                            services
                            storage
                            buildMeters
                            onHoldServices
                        } else if state.usage.error == nil {
                            LAALoadingDots()
                        }
                    }
                }
            }
            .padding(.horizontal, LAASpacing.x5)
            .padding(.top, LAASpacing.x4)
            .padding(.bottom, LAASpacing.x8)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        if isModalSheet {
            base
        } else {
            base.refreshable { await refresh() }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: LAASpacing.x3) {
                usageTitle.fixedSize()
                Spacer(minLength: 0)
                refreshButton.fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
                usageTitle
                refreshButton.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var usageTitle: some View {
        Text(verbatim: "Usage").laaTextStyle(.title).foregroundStyle(LAAColor.text)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(state.updatedAt == nil ? "" : LAACopy.Usage.updated)
            .accessibilityIdentifier("laa.usage.updated")
    }

    private var refreshButton: some View {
        let disabled = syncing || bridge.status != .paired
        let metrics = LAAButtonMetrics.chromeIcon
        return Button { Task { await refresh() } } label: {
            LAARefreshGlyph(spinning: syncing, size: metrics.glyph)
                .foregroundStyle(disabled ? LAAColor.secondaryText : LAAColor.link)
                .frame(width: metrics.glyph, height: metrics.glyph, alignment: .center)
                .frame(width: metrics.visual, height: metrics.visual, alignment: .center)
                .laaGlass(in: Circle(), interactive: !disabled)
                .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
                .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(Text(verbatim: "Sync"))
        .accessibilityValue(syncing ? AppLocalization.string("Syncing") : "")
        .accessibilityIdentifier("laa.usage.refresh")
        .macTooltip("Sync")
    }

    private var connection: some View {
        HStack(spacing: LAASpacing.x3) {
            Text(verbatim: bridge.status == .revoked || bridge.status == .unauthorized
                 ? "接続が無効です。Macと再接続してください。" : "Macとの接続が必要です。「Connect」から設定してください。")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: 0)
            Button { showPairing = true } label: {
                Text(verbatim: "Connect").laaControlHitTarget()
            }
            .buttonStyle(.plain).foregroundStyle(LAAColor.link)
            .accessibilityIdentifier("laa.bridge.openPairing")
        }
    }

    @ViewBuilder private var feedError: some View {
        if let problem = state.usage.error {
            if case .bridge(let error) = problem, error.isConnectionInterrupted, state.usage.value != nil {
                LAAReconnectNotice(active: state.isRefreshing)
                    .accessibilityIdentifier("laa.usage.error")
            } else {
                HStack(spacing: LAASpace.s12) {
                    Text(verbatim: problem.japaneseText)
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("laa.usage.error")
                    Spacer(minLength: 0)
                    Button { Task { await refresh() } } label: {
                        Text(verbatim: "Retry").laaControlHitTarget()
                    }
                    .buttonStyle(.plain).foregroundStyle(LAAColor.link)
                    .disabled(state.isRefreshing)
                }
            }
        }
    }

    private func isOpen(_ id: String) -> Bool { expandedGroups.split(separator: ",").contains { $0 == id } }

    private func toggle(_ id: String) {
        var open = Set(expandedGroups.split(separator: ",").map(String.init))
        if open.contains(id) { open.remove(id) } else { open.insert(id) }
        withAnimation(LAAGlassMotion.event(.bar)) { expandedGroups = open.sorted().joined(separator: ",") }
    }

    private func isBenefitsOpen(_ id: String) -> Bool {
        LAAUsageCardModel.benefitsOpen(id, collapsed: collapsedGroups)
    }

    private func toggleBenefits(_ id: String) {
        let next = LAAUsageCardModel.toggledBenefits(id, collapsed: collapsedGroups)
        withAnimation(LAAGlassMotion.event(.bar)) { collapsedGroups = next }
    }

    /// Active service cards in one column, preceded by the self-explanatory
    /// 1-card-1-role meter routing pipeline; held/cancelling providers sit in
    /// the bottom collapsed `On Hold` disclosure.
    private var services: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            if state.usage.value == nil && state.isRefreshing {
                LAALoadingDots()
            } else {
                let items = state.usage.value ?? []
                if let priorityError {
                    Text(verbatim: priorityError).laaTextStyle(.note).foregroundStyle(LAAColor.caution)
                }
                LAAUsageRoutingFlowView(
                    pipeline: LAAUsageRoutingModel.buildPipeline(
                        items: items,
                        priority: priorities["google"],
                        now: evaluatedAt
                    ),
                    selectedNodeID: $selectedFlowNode
                )
                ForEach(LAAWidgetUsageBuilder.activeCardSlots.filter { $0.provider != "codex-plus" && $0.provider != LAAWidgetUsageBuilder.benefitsGroup }, id: \.provider) { slot in
                    slotCard(slot, items: items)
                }
            }
        }
    }

    /// Bottom-placed collapsed-by-default disclosure holding cancelling/held
    /// services (Claude Ultra, ChatGPT (Pi), OpenCode, Claude API, Refuseless)
    /// without cluttering active usage. A held service the feed no longer
    /// lists (ChatGPT (Pi) and Refuseless stopped reading, 2026-12-11) has no
    /// card: it would only ever say 「未取得」.
    @ViewBuilder private var onHoldServices: some View {
        let items = state.usage.value ?? []
        let heldSlots = LAAUsageCardModel.listedOnHoldSlots(items)
        if !heldSlots.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                LAAOnHoldDisclosureRow(
                    count: heldSlots.count,
                    isExpanded: $showOnHold,
                    accessibilityIdentifier: "laa.usage.onHold.toggle"
                )
                if showOnHold {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(heldSlots, id: \.provider) { slot in
                            slotCard(slot, items: items)
                        }
                    }
                    .transition(.opacity)
                    .accessibilityIdentifier("laa.usage.onHold.content")
                }
            }
        }
    }

    @ViewBuilder private func slotCard(_ slot: LAAWidgetUsageBuilder.Slot, items: [LAAUsageItem]) -> some View {
        switch slot.reading {
        case .accountGroup:
            googleCard(slot, items: items)
            if let runtime = LAAColabDisplay(items: items, now: evaluatedAt) {
                LAAColabCard(display: runtime, now: evaluatedAt)
            }
        case .benefits:
            EmptyView() // The corresponding account row contains these meters.
        case .balance, .credits:
            amountCard(slot, items: items)
        case .weeklyQuota where slot.provider == "codex":
            subscriptionCard(items)
        case .weeklyQuota:
            let item = LAAUsageCardModel.item(slot.provider, in: items)
            LAAUsageProviderCard(provider: slot.provider, name: slot.name,
                                 role: Self.roleSubtitle(for: slot.provider),
                                 windows: LAAUsageCardModel.windows(provider: slot.provider, item: item, now: evaluatedAt),
                                 note: item.flatMap(age), now: evaluatedAt) { EmptyView() }
        }
    }

    private static func roleSubtitle(for provider: String) -> String? {
        switch provider {
        case "claude": "Design"
        case "opengateway": "ZDR DeepSeek"
        case "codex": "Review · Advisory"
        case "muse": "Media"
        default: nil
        }
    }

    private func chevron(open: Bool, id: String, name: String, action: ((String) -> Void)? = nil) -> some View {
        Button { (action ?? toggle)(id) } label: {
            Image(systemName: "chevron.down")
                .laaTextStyle(.note).fontWeight(.regular).foregroundStyle(LAAColor.secondaryText)
                .rotationEffect(.degrees(open ? 180 : 0))
                .frame(width: laaDesktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget, height: laaDesktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(verbatim: open ? LAACopy.Usage.expanded : LAACopy.Usage.collapsed))
        .accessibilityIdentifier("laa.usage.group.\(id)")
    }

    private func choose(_ provider: String, _ account: String) {
        guard pendingProvider == nil,
              let preference = priorities[provider],
              LAAUsageRoutingModel.isSelectablePriority(accountKey: account, priority: preference),
              preference.preferred != account else { return }
        let revision = bridge.revision
        pendingProvider = provider
        Task { @MainActor in
            defer { pendingProvider = nil }
            do {
                let body = try JSONEncoder().encode(["provider": provider, "account": account])
                let result: [String: LAAUsagePriority] = try await LAAWorkHTTP.write(
                    bridge, path: "/v1/usage/priority", body: body, key: LAABridgeIdempotencyKey())
                guard revision == bridge.revision else { priorities = [:]; return }
                priorities = result
                priorityError = result[provider]?.preferred == account ? nil : "優先設定を確認できません。"
            } catch {
                priorityError = "優先設定を確認できません。同期して再試行してください。"
            }
        }
    }

    private func accountChoice(_ provider: String, _ account: String, _ title: String, item: LAAUsageItem?) -> some View {
        let preference = priorities[provider]
        let isGoogle = provider == "google"
        let seatRole: LAAUsageSeatRole? = isGoogle
            ? LAAUsageRoutingModel.seatRole(accountKey: account, item: item, priority: preference)
            : nil
        let isReserved = seatRole == .reserved
        let enabled = !isReserved && LAAUsageRoutingModel.isSelectablePriority(accountKey: account, priority: preference)
        let selected = !isReserved && preference?.preferred == account
        return HStack(spacing: LAASpace.s8) {
            Button { choose(provider, account) } label: {
                HStack(spacing: LAASpace.s8) {
                    Image(systemName: isReserved ? "square" : (selected ? "largecircle.fill.circle" : "circle"))
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.secondaryText)
                    Text(verbatim: title).laaTextStyle(.body).fontWeight(.medium)
                    if selected {
                        Text("優先").laaTextStyle(.note).foregroundStyle(LAAColor.link)
                    } else if isReserved {
                        Text(verbatim: LAAUsageSeatRole.reserved.badgeText)
                            .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                            .foregroundStyle(LAAColor.secondaryText)
                            .padding(.horizontal, LAASpace.s8)
                            .padding(.vertical, 2)
                            .overlay {
                                RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                                    .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                            }
                            .accessibilityIdentifier("laa.usage.reserved.\(account)")
                    } else if seatRole == .overflow {
                        Text(verbatim: LAAUsageSeatRole.overflow.badgeText)
                            .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                .frame(minHeight: laaDesktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled || pendingProvider != nil)
            .accessibilityLabel(Text(verbatim: isReserved ? "\(title) Reserved 0%" : title + "を優先"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("laa.usage.prefer.\(provider).\(account)")
            Spacer(minLength: 0)
            if !isReserved, let item, let status = LAAUsageCardModel.activeStatusLabel(for: item) {
                activeStatusBadge(status, itemID: item.id)
            }
            if let item, let stamp = age(item) {
                Text(verbatim: stamp).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
            }
        }
    }

    private func googleCard(_ slot: LAAWidgetUsageBuilder.Slot, items: [LAAUsageItem]) -> some View {
        let accounts = LAAUsageCardModel.ultraAccounts(LAAUsageCardModel.accounts(items))
        let googlePriority = priorities["google"]
        // Keep Ultra 1 and Ultra 2 permanently visible even when Ultra 2 is excluded at 0% allocation drain.
        // Order mirrors the routing pipeline above: Active Ultra seats -> Pro Sub4 Overflow -> Reserve boundary -> Reserved Ultra seats.
        let visible = LAAUsageRoutingModel.visibleUltraSeats(items: items, priority: googlePriority)
        let activeSeats = visible.filter { seat in
            let key = seat == 1 ? "ultra" : "ultra\(seat)"
            let account = accounts.first { LAAWidgetUsageBuilder.googleAccountID(for: $0.id) == key }
            return LAAUsageRoutingModel.seatRole(accountKey: key, item: account, priority: googlePriority) != .reserved
        }
        let reservedSeats = visible.filter { !activeSeats.contains($0) }
        let allAccounts = LAAUsageCardModel.accounts(items)
        let proKeys = LAAUsageRoutingModel.visibleProKeys(items: items, priority: googlePriority)
        return LAAUsageProviderCard(provider: slot.provider, name: "Google AI",
                                    role: "\(LAAUsageRoutingModel.googleRole) · Overflow · Reserve",
                                    windows: [], note: nil, now: evaluatedAt) {
            if pendingProvider == "google" { ProgressView().controlSize(.small) }
        } extra: {
            ForEach(activeSeats, id: \.self) { seat in
                googleUltraSeatSection(seat: seat, accounts: accounts, items: items, isReserved: false)
            }
            ForEach(proKeys, id: \.self) { key in
                let account = allAccounts.first { LAAWidgetUsageBuilder.googleAccountID(for: $0.id) == key }
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    Divider()
                    accountChoice("google", key, "Pro " + key.capitalized, item: account)
                    if key == "sub4" {
                        Text(verbatim: "2027/01/21 JST").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                    }
                    LAAUsageWindowGrid(windows: LAAUsageCardModel.windows(provider: "google-ai-pro-" + key, item: account, now: evaluatedAt), now: evaluatedAt)
                }
                .accessibilityIdentifier("laa.usage.account.\(key)")
            }
            ForEach(reservedSeats, id: \.self) { seat in
                googleUltraSeatSection(seat: seat, accounts: accounts, items: items, isReserved: true)
            }
        }
    }

    private func googleUltraSeatSection(
        seat: Int,
        accounts: [LAAUsageItem],
        items: [LAAUsageItem],
        isReserved: Bool
    ) -> some View {
        let key = seat == 1 ? "ultra" : "ultra\(seat)"
        let account = accounts.first { LAAWidgetUsageBuilder.googleAccountID(for: $0.id) == key }
        let group = LAAWidgetUsageBuilder.benefitsGroup(seat: seat)
        let provider = LAAWidgetUsageBuilder.ultraProviderID(seat: seat)
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            if isReserved {
                LAAReserveIsolationRule(orientation: .horizontal)
            } else {
                Divider()
            }
            accountChoice("google", key, "Ultra \(seat)", item: account)
            LAAUsageWindowGrid(windows: LAAUsageCardModel.windows(provider: provider, item: account, now: evaluatedAt), now: evaluatedAt)
            if let pi = LAAUsageCardModel.piGoogleSeat(seat: seat, item: account, items: items, now: evaluatedAt) {
                LAAPiGoogleNestedSection(display: pi, now: evaluatedAt)
            }
            let open = isBenefitsOpen(group)
            HStack {
                Text("Flow・音楽・ストレージ").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                Spacer()
                chevron(open: open, id: group, name: "Ultra \(seat)", action: toggleBenefits)
            }
            if open {
                LAAUsageWindowGrid(windows: LAAUsageCardModel.benefits(items, now: evaluatedAt, group: group), now: evaluatedAt)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.account.\(key)")
    }

    private func subscriptionCard(_ items: [LAAUsageItem]) -> some View {
        LAAUsageProviderCard(provider: "codex", name: "ChatGPT", role: "Review · Advisory", windows: [], note: nil, now: evaluatedAt) {
            if pendingProvider == "openai" { ProgressView().controlSize(.small) }
        } extra: {
            ForEach(["pro", "plus"], id: \.self) { key in
                let provider = key == "pro" ? "codex" : "codex-plus"
                let item = LAAUsageCardModel.item(provider, in: items)
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    Divider()
                    accountChoice("openai", key, key == "pro" ? "Pro" : "Plus", item: item)
                    LAAUsageWindowGrid(windows: LAAUsageCardModel.windows(provider: provider, item: item, now: evaluatedAt), now: evaluatedAt)
                }
            }
            Text("新規実行で利用可能なアカウントを優先します。").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
        }
    }

    private func activeStatusBadge(_ status: String, itemID: String) -> some View {
        HStack(spacing: LAASpace.s4) {
            Circle().fill(LAAColor.link).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(verbatim: status).laaTextStyle(.note).fontWeight(.medium).foregroundStyle(LAAColor.link)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.usage.active.\(itemID)")
    }

    /// AI Ultra (Others), then AI Ultra 2 (Others) and any later account's
    /// (2026-12-09): open by default (2026-12-11), every metered extra with its
    /// value, expiry and fetch time, then the account's Web Gemini 5h and 7d
    /// (2026-12-11); an unknown value names why (「規約同意待ち」…) and falls
    /// back to 「未取得」 only for a plain failed read; closed, the header.
    /// Magnific, Claude API and Refuseless: the amount, its meter, the
    /// expiry and, in the header, when it was fetched.
    @ViewBuilder private func amountCard(_ slot: LAAWidgetUsageBuilder.Slot, items: [LAAUsageItem]) -> some View {
        let reading = LAAUsageCardModel.amount(provider: slot.provider, items: items, now: evaluatedAt)
        let item = items.first { $0.id == "provider.\(slot.provider).\(reading.id)" && $0.source == "codexbar-usage-proxy" }
        let billing = LAAUsageGroup.billingURL(for: "provider.\(slot.provider).balance")
        LAAUsageProviderCard(provider: slot.provider, name: slot.name, role: Self.roleSubtitle(for: slot.provider), windows: [reading],
                             note: LAAUsageCardModel.fetched(item, now: evaluatedAt), now: evaluatedAt) {
            if let billing {
                Link(destination: billing) {
                    Image(systemName: "arrow.up.right").laaTextStyle(.note).foregroundStyle(LAAColor.link)
                        .frame(width: laaDesktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget, height: laaDesktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: slot.name))
                .accessibilityIdentifier("laa.usage.billing")
            }
        }
    }

    /// The day a credit lapses, as its billing page names it
    /// (a UTC date). Nil for anything that is not such a date.
    static func expiryNote(_ text: String?) -> String? { LAAUsageValueText.expiry(text) }

    @ViewBuilder private var storage: some View {
        let items = LAACapacity.items(state.usage.value ?? [])
        let rows = VStack(alignment: .leading, spacing: LAASpacing.x2) {
            sectionTitle("Storage")
            VStack(spacing: 0) {
                if items.isEmpty {
                    readingRow(name: "Capacity", result: nil, age: nil, fraction: nil, note: nil)
                }
                ForEach(items) { item in
                    let reading = LAACapacity.reading(item, at: evaluatedAt, allowHistorical: true)
                    let result = reading.map { LAACapacity.bytes($0.availableBytes, locale: locale) }
                    let note = reading.map {
                        "Used " + LAACapacity.bytes($0.usedBytes, locale: locale) + " / " + LAACapacity.bytes($0.totalBytes, locale: locale)
                    }
                    readingRow(name: item.id == "capacity.google-drive.ultra" ? item.label : LAACapacity.name(item.id), result: result, age: age(item),
                               fraction: reading?.usedFraction, level: reading.map {
                                   switch $0.level {
                                   case .critical: .critical
                                   case .warning: .caution
                                   default: LAAMeterLevel(remaining: 1 - $0.usedFraction)
                                   }
                               }, note: note, valueLabel: "Free")
                        .accessibilityIdentifier("laa.capacity.\(item.id)")
                }
            }

        }
        #if DEBUG
        if LAALabCaptureFixture.enabled {
            // Keep the storage group and its individual capacity rows
            // addressable after scrolling in the capture XCTest.
            rows.accessibilityElement(children: .contain).accessibilityIdentifier("laa.capacity")
        } else {
            rows.accessibilityIdentifier("laa.capacity")
        }
        #else
        rows.accessibilityIdentifier("laa.capacity")
        #endif
    }

    /// Build lanes below Storage (2026-12-26): Xcode Cloud's 25-hour month and
    /// Grok Build Mac VM's shared weekly share, drawn as Storage's used-meter
    /// rows. An unread lane says why and draws an empty track, never 0.
    private var buildMeters: some View {
        let items = state.usage.value ?? []
        return VStack(alignment: .leading, spacing: LAASpacing.x2) {
            sectionTitle("Build")
            VStack(spacing: 0) {
                ForEach(LAABuildMeterModel.rows(items, now: evaluatedAt)) { row in
                    let lines = LAABuildMeterModel.noteLines(row)
                    readingRow(name: row.name, result: LAABuildMeterModel.result(row),
                               age: items.first { $0.id == row.id }.flatMap(age),
                               fraction: row.usedFraction,
                               level: row.remainingPercent.map { LAAMeterLevel(remaining: $0 / 100) },
                               note: lines.isEmpty ? nil : lines.joined(separator: "\n"))
                        .accessibilityIdentifier("laa.usage.build.\(row.id)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.build")
    }

    private func sectionTitle(_ text: String) -> some View {
        LAASectionHeader(text)
    }

    private func readingRow(provider: String? = nil, name: String, result: String?, age: String?, fraction: Double?,
                            level: LAAMeterLevel? = nil, note: String?, nameLink: URL? = nil,
                            valueLabel: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                    readingHeading(name, link: nameLink, provider: provider).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: LAASpace.s8)
                    readingValue(result, label: valueLabel, age: age).fixedSize()
                }
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    readingHeading(name, link: nameLink, provider: provider)
                    readingValue(result, label: valueLabel, age: age)
                }
            }
            LAAUsageMeterTrack(fraction: fraction, level: level, mode: .used)
            if let note {
                Text(verbatim: note).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
        }
        .padding(.vertical, LAASpace.s12)
        .frame(maxWidth: .infinity, minHeight: laaDesktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func readingHeading(_ name: String, link: URL?, provider: String?) -> some View {
        if let provider, LAAUsageProviderMark.asset(for: provider) != nil {
            HStack(spacing: LAASpace.s8) {
                LAAUsageProviderMark(provider: provider)
                readingName(name, link: link)
            }
        } else {
            readingName(name, link: link)
        }
    }

    @ViewBuilder private func readingName(_ name: String, link: URL?) -> some View {
        if let link {
            Link(destination: link) {
                Label { Text(verbatim: name).laaTextStyle(.body) } icon: { Image(systemName: "arrow.up.right").laaTextStyle(.note) }
                    .foregroundStyle(LAAColor.link)
                    .frame(minHeight: laaDesktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.usage.billing")
        } else {
            Text(verbatim: name).laaTextStyle(.body).foregroundStyle(LAAColor.text)
        }
    }

    private func readingValue(_ result: String?, label: String?, age: String?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                readingAmount(result, label: label)
                if result != nil, let age {
                    Text(verbatim: age).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
            }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                readingAmount(result, label: label)
                if result != nil, let age {
                    Text(verbatim: age).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
            }
        }
    }

    private func readingAmount(_ result: String?, label: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
            if let result {
                if let label {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                        Text(verbatim: label).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        amountText(result)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "\(label) \(result)"))
                    .accessibilityIdentifier("laa.usage.capacity.free")
                } else {
                    amountText(result)
                }
            }
        }
    }

    private func amountText(_ amount: String) -> some View {
        Text(verbatim: amount).laaTextStyle(.secondary).monospacedDigit().foregroundStyle(LAAColor.text)
    }

    private func age(_ item: LAAUsageItem) -> String? {
        guard LAAUsageFreshness.isPast(item, at: evaluatedAt), let observed = LAAUsageItem.date(item.observedAt) else { return nil }
        return LAAUsageAge.text(observed, at: evaluatedAt)
    }

    private func refreshHistoryLoop() async {
        while !Task.isCancelled {
            await history.refresh(bridge)
            let loading = history.snapshot?.status == "building"
            do { try await Task.sleep(for: .seconds(loading ? 5 : 300)) } catch { return }
        }
    }

    private func refresh() async {
        if showingHistory {
            await history.refresh(bridge)
            return
        }
        await state.refreshAndPublish(bridge: bridge, manual: true)
        evaluatedAt = Date()
    }

}

#endif
