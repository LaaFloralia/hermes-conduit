#if LAA_BUILD
import LAAKit
import SwiftUI

/// Bridge `/v1/usage/priority` entry per provider.
/// `excluded` carries permanently-visible standby seats (e.g. `ultra2` at 0% allocation drain)
/// that must remain visible on Usage with live meters while staying out of automatic routing.
struct LAAUsagePriority: Decodable, Equatable, Sendable {
    let preferred: String
    let accounts: [String]
    let excluded: [String]?

    init(preferred: String, accounts: [String], excluded: [String]? = nil) {
        self.preferred = preferred
        self.accounts = accounts
        self.excluded = excluded
    }
}

/// Live routing role of a Google AI pool seat on the Usage screen.
enum LAAUsageSeatRole: String, Equatable, Sendable {
    case active
    case overflow
    case reserved
    case standby

    var badgeText: String {
        switch self {
        case .active: "Active"
        case .overflow: "Overflow"
        case .reserved: "Reserved 0%"
        case .standby: "Standby"
        }
    }
}

/// The four roles of the Usage routing diamond: one role per tile.
enum LAAUsageRoutingNodeID: String, CaseIterable, Identifiable, Equatable, Sendable {
    case primary
    case design
    case build
    case review

    var id: String { rawValue }

    var number: String {
        switch self {
        case .primary: "01"
        case .design: "02"
        case .build: "03"
        case .review: "04"
        }
    }
}

/// One tile of the diamond and its inspector copy. It carries no quota numbers:
/// the meter cards directly below the diagram show those.
struct LAAUsageRoutingNode: Identifiable, Equatable, Sendable {
    let id: LAAUsageRoutingNodeID
    let title: String
    let shortTitle: String
    let role: String
    /// Provider whose mark is drawn; nil draws the code icon.
    let provider: String?
    let mark: LAAFlowMark
    let receives: String
    let handsOff: String
    let note: String

    var number: String { id.number }

    var stateLabel: String { Self.stateLabel(mark) }

    static func stateLabel(_ mark: LAAFlowMark) -> String {
        switch mark {
        case .active, .idle: "Ready"
        case .attention, .error: "Low"
        case .unread: "Unread"
        }
    }
}

struct LAAUsageRoutingPipeline: Equatable, Sendable {
    let primary: LAAUsageRoutingNode
    let design: LAAUsageRoutingNode
    let build: LAAUsageRoutingNode
    let review: LAAUsageRoutingNode

    var allNodes: [LAAUsageRoutingNode] { [primary, design, build, review] }

    func node(for id: LAAUsageRoutingNodeID) -> LAAUsageRoutingNode {
        switch id {
        case .primary: primary
        case .design: design
        case .build: build
        case .review: review
        }
    }
}

/// `01` forks to `02` and `03`, which merge into `04`.
enum LAAUsageRoutingGeometry {
    /// iPhone 390 content width; also the width before a proposal arrives.
    static let idealWidth: CGFloat = 358
    static let maxWidth: CGFloat = 640
    private static let rowPitch = LAAFlowMetrics.nodeHeight + LAAFlowMetrics.rowGap

    static func plan(width: CGFloat, scale: CGFloat = 1) -> LAAFlowPlan {
        let cell = width / 3
        let top = LAAFlowMetrics.tile / 2 * scale
        let bottom = top + rowPitch * scale
        let middle = (top + bottom) / 2
        let centres = [
            CGPoint(x: cell / 2, y: middle),
            CGPoint(x: width / 2, y: top),
            CGPoint(x: width / 2, y: bottom),
            CGPoint(x: width - cell / 2, y: middle),
        ]
        return LAAFlowPlan(
            width: width,
            height: (rowPitch + LAAFlowMetrics.nodeHeight) * scale,
            cell: cell,
            centres: centres,
            scale: scale
        ) { tiles, overlap in
            [(0, 1, cell, 0), (0, 2, cell, 0), (1, 3, cell * 2, 1), (2, 3, cell * 2, 1)].map { from, to, turn, step in
                LAAFlowPlan.Link(
                    from: from,
                    to: to,
                    points: [
                        CGPoint(x: tiles[from].maxX - overlap, y: tiles[from].midY),
                        CGPoint(x: turn, y: tiles[from].midY),
                        CGPoint(x: turn, y: tiles[to].midY),
                        CGPoint(x: tiles[to].minX + overlap, y: tiles[to].midY),
                    ],
                    step: step
                )
            }
        }
    }
}

/// Pure testable model for Google AI seat visibility (locking Ultra 2 permanently visible
/// at 0% allocation drain) and the four-role routing diamond.
enum LAAUsageRoutingModel {
    /// Single source for the Google AI Ultra role label on the flow and its card.
    static let googleRole = "Orchestrator"

    /// Ultra seats rendered inside the Google AI card.
    /// Seats 1 and 2 (`Ultra 1`, `Ultra 2`) are ALWAYS visible even when `/v1/usage/priority`
    /// excludes `ultra2` (0% allocation drain) or before the feed reports `ultra2`.
    static func visibleUltraSeats(items: [LAAUsageItem], priority: LAAUsagePriority?) -> [Int] {
        let accounts = LAAUsageCardModel.ultraAccounts(LAAUsageCardModel.accounts(items))
        var seats: Set<Int> = [1, 2]
        seats.formUnion(accounts.compactMap { LAAWidgetUsageBuilder.ultraSeatNumber(forItemID: $0.id) })
        seats.formUnion(LAAUsageCardModel.additionalBenefitSeats(items))
        if let priority {
            seats.formUnion(priority.accounts.compactMap { LAAWidgetUsageBuilder.ultraSeatNumber(forAccountID: $0) })
            seats.formUnion((priority.excluded ?? []).compactMap { LAAWidgetUsageBuilder.ultraSeatNumber(forAccountID: $0) })
        }
        return seats.sorted()
    }

    /// Pro overflow keys (`sub4`, etc.) rendered under Google AI.
    static func visibleProKeys(items: [LAAUsageItem], priority: LAAUsagePriority?) -> [String] {
        let fromFeed = LAAUsageCardModel.accounts(items).compactMap {
            LAAWidgetUsageBuilder.googleAccountID(for: $0.id)
        }.filter { $0.hasPrefix("sub") }
        let fromPriority = (priority?.accounts ?? []).filter { $0.hasPrefix("sub") }
        let merged = Set(fromFeed).union(fromPriority)
        return merged.sorted()
    }

    /// Whether a Google account key can be selected as the active priority route.
    /// Excluded seats (such as `ultra2` at 0% allocation drain) are non-selectable while excluded.
    static func isSelectablePriority(accountKey: String, priority: LAAUsagePriority?) -> Bool {
        guard let priority else { return false }
        if priority.excluded?.contains(accountKey) == true { return false }
        return priority.accounts.contains(accountKey)
    }

    /// Determines the live routing role of a Google account seat (`ultra`, `ultra2`, `sub4`, ...).
    static func seatRole(
        accountKey: String,
        item: LAAUsageItem?,
        priority: LAAUsagePriority?
    ) -> LAAUsageSeatRole {
        if priority?.excluded?.contains(accountKey) == true {
            return .reserved
        }
        if let priority, !priority.accounts.contains(accountKey) {
            return .reserved
        }
        if priority == nil, accountKey == "ultra2", item?.active != true, item?.detail?.active3p != true {
            return .reserved
        }
        if item?.active == true {
            return .active
        }
        if let priority, priority.preferred == accountKey {
            return .active
        }
        if accountKey.hasPrefix("sub") {
            return .overflow
        }
        return .standby
    }

    /// Builds the four roles and their readiness from the Usage feed.
    static func buildPipeline(
        items: [LAAUsageItem],
        priority: LAAUsagePriority?,
        now: Date
    ) -> LAAUsageRoutingPipeline {
        func windows(_ provider: String) -> [LAAUsageCardWindow] {
            LAAUsageCardModel.windows(provider: provider, item: LAAUsageCardModel.item(provider, in: items), now: now)
        }
        return LAAUsageRoutingPipeline(
            primary: LAAUsageRoutingNode(
                id: .primary, title: "Google AI Ultra", shortTitle: "Google AI", role: googleRole,
                provider: LAAWidgetUsageBuilder.googleGroup,
                mark: readiness(remaining: healthiestGoogleSeat(items: items, priority: priority, now: now)),
                receives: "社長の依頼、通常Chat、04からの検収結果",
                handsOff: "デザインは02、定型実装は03へ委譲",
                note: "Work全体を統括。残量と枠の切替は下のメーターに表示。"
            ),
            design: LAAUsageRoutingNode(
                id: .design, title: "Claude Max", shortTitle: "Claude", role: "Design",
                provider: "claude",
                mark: readiness(remaining: lowestRemaining(windows("claude"))),
                receives: "UI/UX、3D、視覚判定、重要な中核設計",
                handsOff: "デザイン成果と評価を04へ提出",
                note: "Opus 5.6 のサブエージェント枠。通常のWork親には使わない。"
            ),
            build: LAAUsageRoutingNode(
                id: .build, title: "DeepSeek", shortTitle: "DeepSeek", role: "Build",
                provider: "deepseek",
                mark: balanceReadiness(LAAUsageCardModel.amount(provider: "opengateway", items: items, now: now)),
                receives: "定型実装、テスト、コード監査（非機密）",
                handsOff: "実装差分とテスト結果を04へ提出",
                note: "保持なし（ZDR）経路。機密、Brain、認証情報は送らない。"
            ),
            review: LAAUsageRoutingNode(
                id: .review, title: "ChatGPT Pro", shortTitle: "ChatGPT", role: "Review",
                provider: "codex",
                mark: readiness(remaining: lowestRemaining(windows("codex"))),
                receives: "02と03の成果物、難所の相談",
                handsOff: "検収結果と差し戻し点を01へ返却",
                note: "GPT-6.3 Astra による独立レビュー。"
            )
        )
    }

    /// The pool keeps working while any routable seat has room, so 01 follows its best seat.
    private static func healthiestGoogleSeat(items: [LAAUsageItem], priority: LAAUsagePriority?, now: Date) -> Double? {
        LAAUsageCardModel.accounts(items).compactMap { item -> Double? in
            guard let key = LAAWidgetUsageBuilder.googleAccountID(for: item.id),
                  seatRole(accountKey: key, item: item, priority: priority) != .reserved else { return nil }
            return lowestRemaining(LAAUsageCardModel.windows(
                provider: "\(LAAWidgetUsageBuilder.googleGroup)-\(key)", item: item, now: now))
        }.max()
    }

    private static func lowestRemaining(_ windows: [LAAUsageCardWindow]) -> Double? {
        let periods = [LAAWidgetUsageBuilder.Period.fiveHour.rawValue, LAAWidgetUsageBuilder.Period.weekly.rawValue]
        return windows.filter { periods.contains($0.id) }.compactMap(\.remainingPercent).min()
    }

    private static func readiness(remaining: Double?) -> LAAFlowMark {
        guard let remaining else { return .unread }
        switch LAAMeterLevel(remainingPercent: remaining) {
        case .critical, .caution: return .attention
        case .normal: return .active
        case .unknown: return .unread
        }
    }

    private static func balanceReadiness(_ balance: LAAUsageCardWindow) -> LAAFlowMark {
        guard balance.amount != nil else { return .unread }
        switch LAAMeterLevel(remaining: balance.fraction) {
        case .critical, .caution: return .attention
        case .normal, .unknown: return .active
        }
    }
}

/// Dashed warm-tan isolation divider separating active routing drain from Ultra 2's 0% reserve vault.
struct LAAReserveIsolationRule: View {
    enum Orientation { case vertical, horizontal }
    let orientation: Orientation

    var body: some View {
        switch orientation {
        case .vertical:
            LineShape(vertical: true)
                .stroke(LAAColor.decorativeTan, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4]))
                .frame(width: 2)
                .padding(.vertical, LAASpace.s4)
                .accessibilityHidden(true)
        case .horizontal:
            HStack(spacing: LAASpace.s8) {
                LineShape(vertical: false)
                    .stroke(LAAColor.decorativeTan, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4]))
                    .frame(height: 2)
                Text(verbatim: "RESERVE · 0% DRAIN")
                    .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                    .tracking(0.8)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize()
                LineShape(vertical: false)
                    .stroke(LAAColor.decorativeTan, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4]))
                    .frame(height: 2)
            }
            .accessibilityHidden(true)
        }
    }

    private struct LineShape: Shape {
        let vertical: Bool
        func path(in rect: CGRect) -> Path {
            var p = Path()
            if vertical {
                p.move(to: CGPoint(x: rect.midX, y: rect.minY))
                p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            } else {
                p.move(to: CGPoint(x: rect.minX, y: rect.midY))
                p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
            return p
        }
    }
}

// MARK: - Routing diamond

/// The routing diamond on paper between two hairlines, with its inline inspector below.
struct LAAUsageRoutingFlowView: View {
    let pipeline: LAAUsageRoutingPipeline
    @Binding var selectedNodeID: LAAUsageRoutingNodeID?

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaDesktop) private var desktop

    private var scale: CGFloat { LAAType.platformScale }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            Rectangle().fill(LAAColor.text).frame(height: LAAStroke.rule)
                .accessibilityHidden(true)

            headerRow

            if LAAFlowMetrics.stacks(typeSize) {
                stackLayout
            } else {
                diamond
            }

            if let selectedNodeID {
                inspector(for: pipeline.node(for: selectedNodeID))
                    .transition(.opacity)
            }

            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
        }
        .padding(.vertical, LAASpace.s4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.routingFlow")
    }

    // MARK: Header

    var headerRow: some View {
        ViewThatFits(in: .horizontal) {
            // Reserve the gap between columns without compressing either label group.
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                sectionLabel.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: LAASpace.s72 * scale)
                legend
            }
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                sectionLabel
                ViewThatFits(in: .horizontal) {
                    legend
                    VStack(alignment: .leading, spacing: LAASpace.s4) { legendItems }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sectionLabel: some View {
        Text(verbatim: "ROUTING FLOW")
            .laaTextStyle(.section)
            .tracking(1.1)
            .foregroundStyle(LAAColor.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private var legend: some View {
        HStack(spacing: LAASpace.s12) { legendItems }
            .fixedSize(horizontal: true, vertical: false)
    }

    private var legendItems: some View {
        ForEach([LAAFlowMark.active, .attention, .unread], id: \.self) { mark in
            HStack(spacing: LAASpace.s4) {
                LAAFlowMarkView(mark: mark)
                Text(verbatim: LAAUsageRoutingNode.stateLabel(mark))
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
    }

    // MARK: Layouts

    private var diamond: some View {
        let scale = scale
        return LAAFlowGraph(
            idealWidth: LAAUsageRoutingGeometry.idealWidth * scale,
            plan: { LAAUsageRoutingGeometry.plan(width: $0, scale: scale) }
        ) {
            ForEach(pipeline.allNodes) { nodeButton($0) }
        }
        .frame(maxWidth: LAAUsageRoutingGeometry.maxWidth * scale)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// Large text: the two parallel roles sit together, joined to 01 above and 04 below.
    private var stackLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            nodeButton(pipeline.primary, stack: .init(joinsAbove: false, joinsBelow: true))
            LAAFlowStackConnector(step: 0)
                .overlay(alignment: .leading) {
                    Text(verbatim: "Parallel")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize()
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .padding(.leading, (LAAFlowMetrics.tile + LAASpace.s12) * scale)
                }
                .zIndex(-1)
            nodeButton(pipeline.design, stack: .init(joinsAbove: true, joinsBelow: false))
            nodeButton(pipeline.build, stack: .init(joinsAbove: false, joinsBelow: true))
                .padding(.top, LAAFlowMetrics.rowGap * scale)
            LAAFlowStackConnector(step: 1)
                .zIndex(-1)
            nodeButton(pipeline.review, stack: .init(joinsAbove: true, joinsBelow: false))
        }
    }

    private func nodeButton(
        _ node: LAAUsageRoutingNode,
        stack: LAAFlowNodeStack? = nil
    ) -> some View {
        let selected = selectedNodeID == node.id
        return Button {
            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                selectedNodeID = selected ? nil : node.id
            }
        } label: {
            LAAFlowNode(
                number: node.number,
                mark: node.mark,
                title: node.title,
                shortTitle: node.shortTitle,
                detail: node.role,
                isFocal: node.id == .primary,
                artwork: node.provider == nil ? .icon : .mark,
                isSelected: selected,
                stack: stack
            ) {
                if let provider = node.provider {
                    // The enlarged mark is centred in the shared icon box so all four marks
                    // keep the same centre; the frame does not clip the transparent padding.
                    LAAUsageProviderMark(provider: provider, size: providerMarkSize(provider))
                        .frame(width: LAAFlowMetrics.iconSize * scale, height: LAAFlowMetrics.iconSize * scale)
                } else {
                    LAAIconImage(.code, size: LAAFlowMetrics.iconSize * scale)
                }
            }
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(node.number) \(node.title), \(node.role)"))
        .accessibilityValue(Text(verbatim: node.stateLabel))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("laa.usage.flow.\(node.id.rawValue)")
    }

    /// The OpenAI blossom artwork carries ~49% padding inside its square viewBox, so at the
    /// shared icon size it reads about half as wide as the Claude and Google marks. Enlarge
    /// it optically so all four marks balance on the diamond. The DeepSeek whale fills its
    /// viewBox edge to edge, so it is drawn slightly smaller to read at the same ~20pt as the
    /// other three marks.
    private func providerMarkSize(_ provider: String) -> CGFloat {
        let base = LAAFlowMetrics.iconSize * scale
        switch provider {
        case "codex", "codex-plus": return base * 1.65
        case "deepseek": return base * 0.84
        default: return base
        }
    }

    // MARK: Inspector

    private func inspector(for node: LAAUsageRoutingNode) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)

            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: "\(node.number) · \(node.title)")
                    .laaTextStyle(.secondary)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: node.role)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.link)
                Spacer(minLength: LAASpace.s4)
                Button {
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        selectedNodeID = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minWidth: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget,
                               minHeight: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Close"))
            }

            Grid(alignment: .leading, horizontalSpacing: LAASpace.s12, verticalSpacing: LAASpace.s8) {
                GridRow {
                    handoffLabel("受ける")
                    handoffValue(node.receives)
                }
                GridRow {
                    handoffLabel("渡す")
                    handoffValue(node.handsOff)
                }
            }

            HStack(alignment: .top, spacing: LAASpace.s8) {
                Rectangle()
                    .fill(LAAColor.decorativeTan)
                    .frame(width: LAAStroke.ruleStrong)
                Text(verbatim: node.note)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, LAASpace.s4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.flow.inspector")
    }

    private func handoffLabel(_ label: String) -> some View {
        Text(verbatim: label)
            .laaTextStyle(.note)
            .fontWeight(.medium)
            .foregroundStyle(LAAColor.link)
            .fixedSize()
    }

    private func handoffValue(_ value: String) -> some View {
        Text(verbatim: value)
            .laaTextStyle(.secondary)
            .foregroundStyle(LAAColor.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
