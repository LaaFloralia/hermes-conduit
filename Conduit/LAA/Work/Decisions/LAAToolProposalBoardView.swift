#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAToolProposalBoardView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaDesktop) private var laaDesktop
    @ObservedObject var board: LAAToolProposalBoard

    @State private var filter: LAAToolProposalFilter = .open
    @State private var selectedPhone: LAAToolProposal?
    @State private var selectedDesktopID: String?
    @State private var userClearedSelection = false
    @FocusState private var listFocused: Bool

    private var filteredItems: [LAAToolProposal] {
        board.items(matching: filter)
    }

    private var rowIDs: [String] { filteredItems.map(\.id) }

    private var selectedDesktopItem: LAAToolProposal? {
        guard let id = selectedDesktopID else { return nil }
        return board.items.first { $0.id == id }
    }

    var body: some View {
        content
            .background(LAAColor.background)
            .tint(LAAColor.link)
            .refreshable { await board.load(bridge) }
            .onChange(of: rowIDs, initial: true) { _, ids in selectFirstIfNeeded(ids) }
            .onChange(of: board.linkedID, initial: true) { _, targetID in
                openLinkedIfPresent(targetID)
            }
            .onChange(of: board.items) { _, _ in
                if let targetID = board.linkedID { openLinkedIfPresent(targetID) }
            }
            .laaPhoneDetail(desktop: laaDesktop, item: $selectedPhone) { item in
                NavigationStack {
                    LAAToolProposalDetailView(
                        item: board.items.first { $0.id == item.id } ?? item,
                        board: board
                    ) {
                        selectedPhone = nil
                    }
                }
                .environmentObject(bridge)
                .laaSheetSize(.page)
            }
            .laaMacSectionCommands(LAAMacSectionCommands(
                canCreate: false,
                canReload: Self.macReloadEnabled(paired: bridge.status == .paired, loading: board.loading),
                reload: { Task { await board.load(bridge) } }
            ))
            .accessibilityIdentifier("work.proposals")
    }

    static func macReloadEnabled(paired: Bool, loading: Bool) -> Bool {
        paired && !loading
    }

    @ViewBuilder private var content: some View {
        switch board.phase {
        case .unsupported:
            message(
                title: LAAToolProposalCopy.unsupported,
                detail: LAAToolProposalCopy.unsupportedDetail,
                identifier: "work.proposals.unsupported"
            )
        case .failed(let text) where board.items.isEmpty:
            message(
                title: LAAToolProposalCopy.loadFailed,
                detail: text,
                identifier: "work.proposals.failure",
                retry: true
            )
        case .idle:
            LAALoadingDots()
                .padding(LAASpace.s24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            if laaDesktop {
                desktopBoard
            } else {
                phoneBoard
            }
        }
    }

    private var noticeText: String? {
        if let failure = board.failure { return failure }
        if case .failed(let text) = board.phase { return text }
        return nil
    }

    @ViewBuilder private var notice: some View {
        if let text = noticeText {
            Group {
                if board.failure == nil && board.readIsStale && !board.items.isEmpty {
                    LAAReconnectNotice(active: board.loading)
                } else {
                    Text(verbatim: text)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("work.proposals.notice")
        }
    }

    private var filterBar: some View {
        let scale = LAADecisionCardMetrics.scale
        return HStack(spacing: LAASpace.s12 * scale) {
            Menu {
                ForEach(LAAToolProposalFilter.allCases) { option in
                    Button {
                        filter = option
                    } label: {
                        HStack {
                            Text(verbatim: option.title)
                            if filter == option { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack(spacing: LAASpace.s4 * scale) {
                    Text(verbatim: filter.title)
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.link)
                    Image(systemName: "chevron.down")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.regular)
                        .frame(width: LAAIconSize.inline * LAAType.platformScale,
                               height: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            .accessibilityIdentifier("work.proposals.filter")

            Spacer(minLength: 0)

            if !filteredItems.isEmpty {
                Text(verbatim: "\(filteredItems.count)")
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }

            if laaDesktop {
                LAAChromeIconButton(systemName: "arrow.clockwise", label: "再読み込み", identifier: "work.proposals.reload") {
                    Task { await board.load(bridge) }
                }
                .disabled(board.loading)
            }
        }
        .padding(.leading, laaDesktop ? LAADecisionCardMetrics.macListLeading : LAADecisionCardMetrics.phoneMargin)
        .padding(.trailing, laaDesktop ? LAADecisionCardMetrics.macListTrailing : LAADecisionCardMetrics.phoneMargin)
        .padding(.top, laaDesktop ? LAASpace.s8 * scale : 0)
        .padding(.bottom, laaDesktop ? LAASpace.s4 * scale : 0)
    }

    private var phoneBoard: some View {
        VStack(alignment: .leading, spacing: 0) {
            filterBar
            if filteredItems.isEmpty && board.failure == nil && !board.loading {
                message(title: LAAToolProposalCopy.noProposals, identifier: "work.proposals.empty")
            } else {
                List {
                    if noticeText != nil {
                        Section {
                            notice
                                .padding(.vertical, LAASpace.s8)
                                .listRowInsets(EdgeInsets(top: 0, leading: LAADecisionCardMetrics.phoneMargin,
                                                          bottom: LAASpace.s8, trailing: LAADecisionCardMetrics.phoneMargin))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                    }
                    Section {
                        ForEach(filteredItems) { item in
                            proposalRow(item, selected: false)
                                .listRowInsets(EdgeInsets(top: 0, leading: LAADecisionCardMetrics.phoneMargin,
                                                          bottom: LAADecisionCardMetrics.cardGap, trailing: LAADecisionCardMetrics.phoneMargin))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                    }
                }
                .listStyle(.plain)
                .textCase(nil)
                .listSectionSpacing(0)
                .scrollIndicators(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var desktopBoard: some View {
        let scale = LAADecisionCardMetrics.scale
        return LAADecisionListDetail {
            VStack(spacing: 0) {
                filterBar
                if filteredItems.isEmpty && board.failure == nil && !board.loading {
                    message(title: LAAToolProposalCopy.noProposals, identifier: "work.proposals.empty")
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: LAADecisionCardMetrics.cardGap) {
                                if noticeText != nil {
                                    notice
                                }
                                ForEach(filteredItems) { item in
                                    proposalRow(item, selected: selectedDesktopID == item.id).id(item.id)
                                }
                            }
                            .padding(.leading, LAADecisionCardMetrics.macListLeading)
                            .padding(.trailing, LAADecisionCardMetrics.macListTrailing)
                            .padding(.top, LAASpace.s8 * scale)
                            .padding(.bottom, LAASpace.s32 * scale)
                        }
                        .onChange(of: selectedDesktopID) { _, id in
                            guard let id else { return }
                            withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) { proxy.scrollTo(id) }
                        }
                    }
                }
            }
            .background(LAAColor.background)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.return) {
                if let next = LAADecisionDesktopSelection.returnSelection(current: selectedDesktopID, navigableIDs: rowIDs) {
                    userClearedSelection = false
                    selectedDesktopID = next
                }
                return .handled
            }
            .accessibilityIdentifier("work.proposals.list")
        } detail: {
            if let item = selectedDesktopItem {
                LAAToolProposalDetailView(item: item, board: board) {}
                    .id(item.id + ":" + (item.status?.rawValue ?? "-"))
            } else {
                LAAMacEmptyDetail(symbol: "wrench.and.screwdriver", title: LAAToolProposalCopy.chooseProposal)
            }
        }
        .onKeyPress(.escape) {
            guard selectedDesktopID != nil else { return .ignored }
            userClearedSelection = true
            selectedDesktopID = nil
            return .handled
        }
        .accessibilityIdentifier("work.proposals.desktop")
    }

    private func proposalRow(_ item: LAAToolProposal, selected: Bool) -> some View {
        let isSettled = item.status == .adopted || item.status == .done
        return LAADecisionCard(
            shape: Self.cardMarkShape(item),
            category: LAAToolProposalCopy.pricingBadge(item.pricingType),
            ref: item.ref,
            trailingStatus: Self.cardTrailingStatus(item),
            title: item.title,
            titleWeight: Self.cardTitleWeight(item),
            summary: LAADecisionCardMetrics.compactPreview(
                item.expectedOutcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? item.rationale : item.expectedOutcome
            ),
            keyLine: LAADecisionCardKeyLine(
                checked: isSettled,
                key: "費用",
                value: LAAToolProposalCopy.cardCostText(item)
            ),
            source: item.targetAppLabel,
            showsImageGlyph: false,
            note: LAAToolProposalCopy.purchaseStateLabel(item).map {
                LAADecisionCardNote(warning: nil, text: $0, action: nil)
            },
            needsAttention: false,
            selected: selected,
            desktop: laaDesktop,
            open: {
                if laaDesktop {
                    userClearedSelection = false
                    selectedDesktopID = item.id
                } else {
                    selectedPhone = item
                }
            },
            accessibilityLabel: LAAToolProposalCopy.accessibilityLabel(item),
            accessibilityIdentifier: "work.proposal.\(item.id)",
            contextMenu: {
                Button {
                    if laaDesktop {
                        userClearedSelection = false
                        selectedDesktopID = item.id
                    } else {
                        selectedPhone = item
                    }
                } label: {
                    Text(verbatim: "Open")
                }
            }
        )
    }

    static func cardMarkShape(_ item: LAAToolProposal) -> LAADecisionCardMarkShape {
        switch item.status {
        case .adopted, .done: .solidCircle
        case .deferred: .hollowSquare
        default: .solidSquare
        }
    }

    static func cardTitleWeight(_ item: LAAToolProposal) -> LAADecisionCardTitleWeight {
        switch item.status {
        case .adopted, .done: .regular
        case .deferred: .medium
        default: .strong
        }
    }

    static func cardTrailingStatus(_ item: LAAToolProposal, now: Date = Date()) -> LAADecisionCardTrailingStatus? {
        if item.status == .adopted {
            return .init(kind: .settled, text: LAAToolProposalCopy.filterAdopted)
        }
        if item.status == .done {
            return .init(kind: .settled, text: "Done")
        }
        if let deadline = LAADecisionCardMetrics.deadlineText(isoDate: item.deferUntil, now: now) {
            return .init(kind: .plain, text: deadline)
        }
        return nil
    }

    private func message(title: String, detail: String? = nil, identifier: String, retry: Bool = false) -> some View {
        VStack(spacing: LAASpace.s12) {
            Text(verbatim: title)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
                .multilineTextAlignment(.center)
            if let detail {
                Text(verbatim: detail)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .multilineTextAlignment(.center)
            }
            if retry {
                Button { Task { await board.load(bridge) } } label: { Text(verbatim: LAACopy.macRefresh) }
                    .laaGlassButton()
            }
        }
        .padding(LAASpace.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(identifier)
    }

    private func openLinkedIfPresent(_ targetID: String?) {
        guard let targetID, let found = board.items.first(where: { $0.id == targetID }) else { return }
        if found.status == .deferred { filter = .deferred }
        else if found.status == .adopted || found.status == .done { filter = .adopted }
        else { filter = .open }
        if laaDesktop {
            userClearedSelection = false
            selectedDesktopID = found.id
        } else {
            selectedPhone = found
        }
        board.linkedID = nil
    }

    private func selectFirstIfNeeded(_ ids: [String]) {
        guard laaDesktop else { return }
        let next = LAADecisionDesktopSelection.reconcile(
            current: selectedDesktopID,
            availableIDs: ids,
            navigableIDs: ids,
            userCleared: userClearedSelection
        )
        guard next != selectedDesktopID else { return }
        withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) {
            selectedDesktopID = next
        }
    }

    private func move(_ delta: Int) {
        guard let next = LAADecisionDesktopSelection.step(current: selectedDesktopID, navigableIDs: rowIDs, delta: delta) else { return }
        userClearedSelection = false
        selectedDesktopID = next
    }
}
#endif
