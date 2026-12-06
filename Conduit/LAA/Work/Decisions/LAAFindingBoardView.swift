#if LAA_BUILD
import LAAKit
import SwiftUI

/// Findings: newest first, one quiet line each. On the Mac the list keeps its
/// column and the chosen finding opens beside it; on the phone, in a sheet.
struct LAAFindingBoardView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaDesktop) private var laaDesktop
    @ObservedObject var board: LAAFindingBoard
    @State private var selected: LAAFinding?
    @State private var selectedID: String?
    @State private var delegated = 0
    @FocusState private var listFocused: Bool
    @State private var viewerOpen = false

    private var rowIDs: [String] { board.items.map(\.id) }
    private var selectedItem: LAAFinding? { selectedID.flatMap { id in board.items.first { $0.id == id } } }

    var body: some View {
        content
            .background(LAAColor.background)
            .tint(LAAColor.link)
            .refreshable { await board.load(bridge) }
            .onChange(of: rowIDs, initial: true) { _, ids in selectFirstIfNeeded(ids) }
            .laaPhoneDetail(desktop: laaDesktop, item: $selected) { item in
                NavigationStack {
                    LAAFindingDetailView(item: board.items.first { $0.id == item.id } ?? item, board: board) {
                        selected = nil
                    }
                }
                .environmentObject(bridge)
                .laaSheetSize(.page)
            }
            .sensoryFeedback(.success, trigger: delegated)
            .laaMacSectionCommands(LAAMacSectionCommands(
                canCreate: false,
                canReload: Self.macReloadEnabled(paired: bridge.status == .paired, loading: board.loading),
                reload: { Task { await board.load(bridge) } }
            ))
            .accessibilityIdentifier("work.findings")
    }

    static func macReloadEnabled(paired: Bool, loading: Bool) -> Bool {
        paired && !loading
    }

    @ViewBuilder private var content: some View {
        switch board.phase {
        case .unsupported:
            message(title: LAAFindingCopy.unsupported, detail: LAAFindingCopy.unsupportedDetail,
                    identifier: "work.findings.unsupported")
        case .failed(let text) where board.items.isEmpty:
            message(title: LAAFindingCopy.loadFailed, detail: text, identifier: "work.findings.failure", retry: true)
        case .idle:
            LAALoadingDots().padding(LAASpace.s24).frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            if board.items.isEmpty && board.failure == nil && !board.loading {
                message(title: LAAFindingCopy.empty, identifier: "work.findings.empty")
            } else if laaDesktop {
                desktopBoard
            } else {
                phoneList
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
                    Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("work.findings.notice")
        }
    }

    private var phoneList: some View {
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
                ForEach(board.items) { item in
                    row(item)
                        .listRowInsets(EdgeInsets(top: 0, leading: LAADecisionCardMetrics.phoneMargin,
                                                  bottom: LAADecisionCardMetrics.cardGap, trailing: LAADecisionCardMetrics.phoneMargin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } header: {
                LAADecisionSectionHeader(title: "Findings", count: board.items.count)
                    .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
                    .padding(.top, LAASpace.s8)
                    .padding(.bottom, LAADecisionCardMetrics.headerToCard)
                    .listRowInsets(EdgeInsets())
                    .background(LAAColor.background)
            }
        }
        .listStyle(.plain)
        .textCase(nil)
        .listSectionSpacing(0)
        .scrollIndicators(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .scrollContentBackground(.hidden)
    }

    private var desktopBoard: some View {
        let scale = LAADecisionCardMetrics.scale
        return LAADecisionListDetail {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: LAADecisionCardMetrics.cardGap) {
                        if noticeText != nil {
                            notice
                        }
                        HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
                            LAADecisionSectionHeader(title: "Findings", count: board.items.count)
                            LAAChromeIconButton(systemName: "arrow.clockwise", label: "再読み込み", identifier: "work.findings.reload") {
                                Task { await board.load(bridge) }
                            }
                            .macTooltip("Reload (⌘R)")
                            .disabled(board.loading)
                        }
                        ForEach(board.items) { item in
                            row(item, selected: selectedID == item.id).id(item.id)
                        }
                    }
                    .padding(.leading, LAADecisionCardMetrics.macListLeading)
                    .padding(.trailing, LAADecisionCardMetrics.macListTrailing)
                    .padding(.top, LAASpace.s16 * scale)
                    .padding(.bottom, LAASpace.s32 * scale)
                }
                .onChange(of: selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { proxy.scrollTo(id) }
                }
            }
            .background(LAAColor.background)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.return) { if selectedID == nil { selectedID = rowIDs.first }; return .handled }
            .onKeyPress(.escape) { guard !viewerOpen else { return .ignored }; selectedID = nil; return .handled }
            .accessibilityIdentifier("work.findings.list")
        } detail: {
            if let item = selectedItem {
                LAAFindingDetailView(item: item, board: board) { }
                    .id(item.id + ":" + (item.status?.rawValue ?? "-"))
                    .environment(\.laaDecisionViewerOpen, $viewerOpen)
            } else {
                LAAMacEmptyDetail(symbol: "lightbulb", title: LAAFindingCopy.choose)
            }
        }
        .accessibilityIdentifier("work.findings.desktop")
    }

    private func row(_ item: LAAFinding, selected: Bool = false) -> some View {
        LAADecisionCard(
            shape: Self.cardMarkShape(item),
            category: Self.cardCategory(item),
            ref: item.ref,
            trailingStatus: LAAFindingCopy.effort(item.effort).map { .init(kind: .plain, text: $0) },
            title: item.title,
            titleWeight: Self.cardTitleWeight(item),
            summary: LAADecisionCardMetrics.compactPreview(item.found),
            keyLine: Self.cardKeyLine(item),
            source: item.sourceLine,
            showsImageGlyph: !item.images.isEmpty,
            note: Self.cardNote(item),
            needsAttention: false,
            selected: selected,
            desktop: laaDesktop,
            open: { show(item) },
            accessibilityLabel: LAAFindingCopy.accessibilityLabel(item),
            accessibilityIdentifier: "work.finding.\(item.id)",
            contextMenu: {
                Button { show(item) } label: { Text(verbatim: "Open") }
                if item.isOpen {
                    Button { Task { if await board.delegate(item, bridge: bridge) { delegated += 1 } } } label: {
                        Text(verbatim: LAAFindingCopy.delegate)
                    }
                    Button { Task { await board.dismiss(item, bridge: bridge) } } label: {
                        Text(verbatim: LAAFindingCopy.dismiss)
                    }
                }
            }
        )
    }

    static func cardMarkShape(_ item: LAAFinding) -> LAADecisionCardMarkShape {
        switch item.status {
        case .open: .solidSquare
        case .delegated: .hollowSquare
        case .done: .solidCircle
        default: .hollowSquare
        }
    }

    static func cardCategory(_ item: LAAFinding) -> String {
        switch item.status {
        case .open: "Open"
        case .delegated: "Delegated"
        case .done: LAAFindingCopy.done
        default: "Open"
        }
    }

    static func cardTitleWeight(_ item: LAAFinding) -> LAADecisionCardTitleWeight {
        switch item.status {
        case .open: .strong
        case .delegated: .medium
        default: .regular
        }
    }

    static func cardKeyLine(_ item: LAAFinding) -> LAADecisionCardKeyLine? {
        let plan = item.plan.trimmingCharacters(in: .whitespacesAndNewlines)
        if !plan.isEmpty {
            return .init(checked: item.status == .done, key: "対応案", value: plan)
        }
        if item.status == .done, let result = item.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty {
            return .init(checked: true, key: "結果", value: result)
        }
        return nil
    }

    static func cardNote(_ item: LAAFinding) -> LAADecisionCardNote? {
        if item.status == .delegated {
            return .init(warning: nil, text: LAAFindingCopy.delegated, action: nil)
        }
        if item.status == .done,
           !item.plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let result = item.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty {
            return .init(warning: nil, text: result, action: nil)
        }
        return nil
    }

    private func message(title: String, detail: String? = nil, identifier: String, retry: Bool = false) -> some View {
        VStack(spacing: LAASpacing.x3) {
            Text(verbatim: title)
                .laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                .multilineTextAlignment(.center)
            if let detail {
                Text(verbatim: detail)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .multilineTextAlignment(.center)
            }
            if retry {
                Button { Task { await board.load(bridge) } } label: { Text(verbatim: "Retry") }
                    .laaGlassButton()
            }
        }
        .padding(LAASpacing.x8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(identifier)
    }

    private func show(_ item: LAAFinding) {
        if laaDesktop { selectedID = item.id } else { selected = item }
    }

    private func selectFirstIfNeeded(_ ids: [String]) {
        guard laaDesktop else { return }
        if let selectedID, ids.contains(selectedID) { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { selectedID = ids.first }
    }

    private func move(_ delta: Int) {
        let ids = rowIDs
        guard !ids.isEmpty else { return }
        guard let current = selectedID.flatMap(ids.firstIndex(of:)) else {
            selectedID = delta > 0 ? ids.first : ids.last
            return
        }
        selectedID = ids[min(max(current + delta, 0), ids.count - 1)]
    }
}
#endif
