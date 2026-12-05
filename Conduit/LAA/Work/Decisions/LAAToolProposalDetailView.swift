#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAToolProposalDetailView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.openURL) private var openURL
    @ObservedObject var board: LAAToolProposalBoard
    let onFinished: () -> Void

    @State private var item: LAAToolProposal
    @State private var showPurchaseDialog = false
    @State private var showDeferDialog = false
    @State private var adoptedTrigger = 0

    init(item: LAAToolProposal, board: LAAToolProposalBoard, onFinished: @escaping () -> Void) {
        _item = State(initialValue: item)
        self.board = board
        self.onFinished = onFinished
    }

    private var sending: Bool { board.sendingIDs.contains(item.id) }

    var body: some View {
        Group {
            if laaDesktop {
                scrollBody.laaReadableWidth(LAADesktopMetrics.documentWidth)
            } else {
                scrollBody.safeAreaInset(edge: .bottom) {
                    if item.isActionable { phoneActionBar }
                }
            }
        }
        .background { if !laaDesktop { LAAColor.background.ignoresSafeArea() } }
        .foregroundStyle(LAAColor.text)
        .tint(LAAColor.link)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !laaDesktop {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton { onFinished() }
                        .accessibilityIdentifier("work.proposal.close")
                }
            }
        }
        .onChange(of: board.items) { _, items in
            if let fresh = items.first(where: { $0.id == item.id }), fresh != item {
                item = fresh
            }
        }
        .sensoryFeedback(.success, trigger: adoptedTrigger)
        .confirmationDialog(
            LAAToolProposalCopy.confirmPurchaseTitle,
            isPresented: $showPurchaseDialog,
            titleVisibility: .visible
        ) {
            purchaseDialogButtons
        } message: {
            Text(verbatim: purchaseDialogMessage)
        }
        .confirmationDialog(
            LAAToolProposalCopy.deferAction,
            isPresented: $showDeferDialog,
            titleVisibility: .visible
        ) {
            Button(LAAToolProposalCopy.deferLater2Weeks) {
                let targetDate = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
                let iso = LAATodayRoutineEngine.isoDate(targetDate)
                Task { await performDefer(until: iso) }
            }
            Button(LAAToolProposalCopy.deferNoDate) {
                Task { await performDefer(until: nil) }
            }
            Button(LAAToolProposalCopy.cancel, role: .cancel) {}
        }
    }

    private var scrollBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s24) {
                header
                rowsSection
                if laaDesktop, item.isActionable { desktopActionBar }
            }
            .padding(.horizontal, laaDesktop ? LAASpacing.x8 : LAASpacing.horizontal)
            .padding(.top, laaDesktop ? LAASpacing.x6 : LAASpacing.x2)
            .padding(.bottom, LAASpacing.x8)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Text(verbatim: item.targetAppLabel)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityIdentifier("work.proposal.app")
            Text(verbatim: item.title)
                .laaTextStyle(.heading)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("work.proposal.title")
            if let purchaseLabel = LAAToolProposalCopy.purchaseStateLabel(item) {
                Text(verbatim: purchaseLabel)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.link)
                    .accessibilityIdentifier("work.proposal.purchase-state")
            }
        }
    }

    private var rowsSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            toolRow
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            detailSection(
                label: LAAToolProposalCopy.cost,
                value: costDetailText,
                monospaced: true,
                identifier: "work.proposal.cost"
            )
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            detailSection(
                label: LAAToolProposalCopy.outcome,
                value: item.expectedOutcome,
                monospaced: false,
                identifier: "work.proposal.outcome"
            )
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            detailSection(
                label: LAAToolProposalCopy.why,
                value: item.rationale,
                monospaced: false,
                identifier: "work.proposal.rationale"
            )
            if let evidence = item.evidence, !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                detailSection(
                    label: LAAToolProposalCopy.evidence,
                    value: evidence,
                    monospaced: false,
                    identifier: "work.proposal.evidence"
                )
            }
            if let effort = LAAToolProposalCopy.effortText(item.effort) {
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                detailSection(
                    label: LAAToolProposalCopy.effort,
                    value: effort,
                    monospaced: false,
                    identifier: "work.proposal.effort"
                )
            }
        }
    }

    private var toolRow: some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: LAAToolProposalCopy.tool)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: item.tool.name)
                        .laaTextStyle(.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.text)
                    if let vendor = item.tool.vendor, !vendor.isEmpty {
                        Text(verbatim: vendor)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                Spacer(minLength: LAASpace.s8)
                if let url = item.tool.safeHTTPSURL {
                    Button { openURL(url) } label: {
                        Text(verbatim: "↗")
                            .laaTextStyle(.body)
                            .foregroundStyle(LAAColor.link)
                            .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: url.host ?? item.tool.name))
                }
            }
        }
        .accessibilityIdentifier("work.proposal.tool")
    }

    private var costDetailText: String {
        let badge = LAAToolProposalCopy.pricingBadge(item.pricingType)
        if item.pricingType == .free { return badge }
        if let cost = item.cost {
            let formatted = LAAToolProposalCopy.formatCost(cost) ?? ""
            let taxNote: String
            if cost.taxIncluded == true { taxNote = "（税込）" }
            else if cost.taxIncluded == false { taxNote = "（税別）" }
            else { taxNote = "" }
            return "\(badge) · \(formatted)\(taxNote)"
        }
        return "\(badge) · \(LAAToolProposalCopy.missingCostNote)"
    }

    private func detailSection(label: String, value: String, monospaced: Bool, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: label)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: value)
                .laaTextStyle(.body)
                .monospacedDigit()
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Actions & Paid-Contract Boundary (§4.2.4)

    @ViewBuilder private var failureText: some View {
        if let failure = board.failure {
            Text(verbatim: failure)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.attention)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("work.proposal.failure")
        }
    }

    private var phoneActionBar: some View {
        VStack(spacing: LAASpace.s8) {
            failureText
            adoptButton(fullWidth: true)
            HStack(spacing: LAASpace.s24) {
                deferButton
                dismissButton
            }
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.vertical, LAASpace.s8)
    }

    private var desktopActionBar: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            failureText
            HStack(spacing: LAASpace.s16) {
                Spacer(minLength: 0)
                dismissButton
                deferButton
                adoptButton(fullWidth: false)
            }
        }
    }

    private func adoptButton(fullWidth: Bool) -> some View {
        Button { handleAdoptTap() } label: {
            Text(verbatim: LAAToolProposalCopy.adopt)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.filledButtonText)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .laaGlassButton(prominent: true)
        .disabled(sending)
        .accessibilityIdentifier("work.proposal.adopt")
    }

    private var deferButton: some View {
        Button { showDeferDialog = true } label: {
            Text(verbatim: LAAToolProposalCopy.deferAction)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
        }
        .buttonStyle(.plain)
        .disabled(sending)
        .accessibilityIdentifier("work.proposal.defer")
    }

    private var dismissButton: some View {
        Button { Task { await performDismiss() } } label: {
            Text(verbatim: LAAToolProposalCopy.dismiss)
                .laaTextStyle(.body)
                .underline()
                .foregroundStyle(LAAColor.secondaryText)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
        }
        .buttonStyle(.plain)
        .disabled(sending)
        .accessibilityIdentifier("work.proposal.dismiss")
    }

    private var purchaseDialogMessage: String {
        switch item.approvalDialogMode {
        case .freeImmediate:
            return ""
        case .paidWithCost(let cost), .freemiumOrUsageWithCost(let cost):
            return LAAToolProposalCopy.paidConfirmationMessage(toolName: item.tool.name, cost: cost)
        case .nonFreeWithoutCost:
            return LAAToolProposalCopy.missingCostNote
        }
    }

    @ViewBuilder private var purchaseDialogButtons: some View {
        switch item.approvalDialogMode {
        case .freeImmediate:
            EmptyView()
        case .paidWithCost:
            Button(LAAToolProposalCopy.approvePurchase, role: .destructive) {
                Task { await performAdopt(purchaseApproved: true) }
            }
            Button(LAAToolProposalCopy.cancel, role: .cancel) {}
        case .freemiumOrUsageWithCost:
            Button(LAAToolProposalCopy.approvePurchase, role: .destructive) {
                Task { await performAdopt(purchaseApproved: true) }
            }
            Button(LAAToolProposalCopy.adoptWithoutPurchase) {
                Task { await performAdopt(purchaseApproved: false) }
            }
            Button(LAAToolProposalCopy.cancel, role: .cancel) {}
        case .nonFreeWithoutCost:
            Button(LAAToolProposalCopy.adoptWithoutPurchase) {
                Task { await performAdopt(purchaseApproved: false) }
            }
            Button(LAAToolProposalCopy.cancel, role: .cancel) {}
        }
    }

    private func handleAdoptTap() {
        switch item.approvalDialogMode {
        case .freeImmediate:
            Task { await performAdopt(purchaseApproved: false) }
        case .paidWithCost, .freemiumOrUsageWithCost, .nonFreeWithoutCost:
            showPurchaseDialog = true
        }
    }

    private func performAdopt(purchaseApproved: Bool) async {
        if await board.adopt(item, purchaseApproved: purchaseApproved, bridge: bridge) {
            adoptedTrigger += 1
            if let fresh = board.items.first(where: { $0.id == item.id }) {
                item = fresh
            }
            if !laaDesktop { onFinished() }
        }
    }

    private func performDefer(until: String?) async {
        if await board.deferProposal(item, until: until, bridge: bridge) {
            if let fresh = board.items.first(where: { $0.id == item.id }) {
                item = fresh
            }
            if !laaDesktop { onFinished() }
        }
    }

    private func performDismiss() async {
        let target = item
        if !laaDesktop { onFinished() }
        await board.dismiss(target, bridge: bridge)
    }
}
#endif
