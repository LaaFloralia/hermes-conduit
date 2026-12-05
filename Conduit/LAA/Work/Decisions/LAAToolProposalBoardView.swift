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
                canReload: bridge.status == .paired && !board.loading,
                reload: { Task { await board.load(bridge) } }
            ))
            .accessibilityIdentifier("work.proposals")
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
        HStack(spacing: LAASpace.s12) {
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
                HStack(spacing: LAASpace.s4) {
                    Text(verbatim: filter.title)
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.link)
                    Image(systemName: "chevron.down")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            .accessibilityIdentifier("work.proposals.filter")

            Spacer(minLength: 0)

            if laaDesktop {
                LAAChromeIconButton(systemName: "arrow.clockwise", label: "再読み込み", identifier: "work.proposals.reload") {
                    Task { await board.load(bridge) }
                }
                .disabled(board.loading)
            }
        }
        .padding(.horizontal, laaDesktop ? LAASpacing.x3 : LAASpacing.horizontal)
    }

    private var phoneBoard: some View {
        VStack(alignment: .leading, spacing: 0) {
            filterBar
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            if filteredItems.isEmpty && board.failure == nil && !board.loading {
                message(title: LAAToolProposalCopy.noProposals, identifier: "work.proposals.empty")
            } else {
                List {
                    if noticeText != nil {
                        notice
                            .padding(.vertical, LAASpace.s8)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(filteredItems) { item in
                        proposalRow(item, selected: false)
                            .listRowInsets(EdgeInsets(top: 0, leading: LAASpacing.horizontal, bottom: 0, trailing: LAASpacing.horizontal))
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(LAAColor.separator)
                    }
                }
                .listStyle(.plain)
                .scrollIndicators(.hidden)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var desktopBoard: some View {
        LAAMacListDetail {
            VStack(spacing: 0) {
                filterBar
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                if filteredItems.isEmpty && board.failure == nil && !board.loading {
                    message(title: LAAToolProposalCopy.noProposals, identifier: "work.proposals.empty")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if noticeText != nil {
                                notice.padding(LAASpacing.x3)
                            }
                            ForEach(filteredItems) { item in
                                proposalRow(item, selected: selectedDesktopID == item.id)
                                    .padding(.horizontal, LAASpacing.x2)
                                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                            }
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
            .onKeyPress(.escape) { selectedDesktopID = nil; return .handled }
            .accessibilityIdentifier("work.proposals.list")
        } detail: {
            if let item = selectedDesktopItem {
                LAAToolProposalDetailView(item: item, board: board) {}
                    .id(item.id + ":" + (item.status?.rawValue ?? "-"))
            } else {
                LAAMacEmptyDetail(symbol: "wrench.and.screwdriver", title: LAAToolProposalCopy.chooseProposal)
            }
        }
        .accessibilityIdentifier("work.proposals.desktop")
    }

    private func proposalRow(_ item: LAAToolProposal, selected: Bool) -> some View {
        Button {
            if laaDesktop { selectedDesktopID = item.id }
            else { selectedPhone = item }
        } label: {
            HStack(alignment: .top, spacing: LAASpace.s12) {
                Text(verbatim: item.statusSymbol)
                    .laaTextStyle(.body)
                    .foregroundStyle(item.isOpen ? LAAColor.link : LAAColor.secondaryText)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: item.title)
                        .laaTextStyle(.body)
                        .fontWeight(item.isOpen ? .semibold : .regular)
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(verbatim: LAAToolProposalCopy.subtitle(item))
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: LAASpace.s8)

                if item.pricingType != .free, let costText = LAAToolProposalCopy.formatCost(item.cost) {
                    Text(verbatim: costText)
                        .laaTextStyle(.secondary)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, LAASpace.s12)
            .padding(.horizontal, laaDesktop ? LAASpace.s8 : 0)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .background(selected ? LAAColor.selectionFill : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("work.proposal.\(item.id)")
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
        if laaDesktop { selectedDesktopID = found.id }
        else { selectedPhone = found }
        board.linkedID = nil
    }

    private func selectFirstIfNeeded(_ ids: [String]) {
        guard laaDesktop else { return }
        if let selectedDesktopID, ids.contains(selectedDesktopID) { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            selectedDesktopID = ids.first
        }
    }

    private func move(_ delta: Int) {
        let ids = rowIDs
        guard !ids.isEmpty else { return }
        guard let current = selectedDesktopID.flatMap(ids.firstIndex(of:)) else {
            selectedDesktopID = delta > 0 ? ids.first : ids.last
            return
        }
        selectedDesktopID = ids[min(max(current + delta, 0), ids.count - 1)]
    }
}
#endif
