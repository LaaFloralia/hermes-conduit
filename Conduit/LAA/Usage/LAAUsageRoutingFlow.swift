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

/// Canonical 1-card-1-role nodes of Hortensia's Usage meter routing pipeline.
enum LAAUsageRoutingNodeID: String, CaseIterable, Identifiable, Equatable, Sendable {
    case ultra1
    case proSub4
    case ultra2
    case claudeMax
    case zdrDS1214

    var id: String { rawValue }
}

/// Visual state tone for a routing node (always paired with a distinct geometric shape).
enum LAAUsageRoutingTone: Equatable, Sendable {
    case active
    case overflow
    case reserved
    case caution
    case critical
    case unknown
}

/// Single role card model in the 1-card-1-role meter routing diagram.
struct LAAUsageRoutingNode: Identifiable, Equatable, Sendable {
    let id: LAAUsageRoutingNodeID
    let number: String
    let kicker: String
    let title: String
    let roleTag: String
    let allocationLabel: String
    let metricPrimary: String
    let metricSecondary: String?
    let tone: LAAUsageRoutingTone
    let isFocal: Bool
    let targetCardID: String
    let receivesJa: String
    let handsOffJa: String
    let boundaryJa: String
}

/// Complete 5-node routing pipeline built deterministically from Usage feed items and `/v1/usage/priority`.
struct LAAUsageRoutingPipeline: Equatable, Sendable {
    let ultra1: LAAUsageRoutingNode
    let proSub4: LAAUsageRoutingNode
    let ultra2: LAAUsageRoutingNode
    let claudeMax: LAAUsageRoutingNode
    let zdrDS1214: LAAUsageRoutingNode

    var allNodes: [LAAUsageRoutingNode] {
        [ultra1, proSub4, ultra2, claudeMax, zdrDS1214]
    }

    /// Active dispatch source feeding the specialist lane (`Claude Max` & `ZDR DS1214`).
    /// Always resolves to the active Google pool seat (`ultra1` or `proSub4`), never `ultra2` reserve.
    var activeDispatchSource: LAAUsageRoutingNodeID {
        proSub4.isFocal ? .proSub4 : .ultra1
    }

    /// Explicit origin caption for the specialist lane in vertical accessibility stacks (Iris HF1),
    /// e.g. `"From 01 Ultra 1"` (or `"From 02 Pro Sub4"` during overflow), never `"Ultra 2"`.
    var specialistSourceCaption: String {
        let source = node(for: activeDispatchSource)
        return "From \(source.number) \(source.title)"
    }

    func node(for id: LAAUsageRoutingNodeID) -> LAAUsageRoutingNode {
        switch id {
        case .ultra1: ultra1
        case .proSub4: proSub4
        case .ultra2: ultra2
        case .claudeMax: claudeMax
        case .zdrDS1214: zdrDS1214
        }
    }
}

/// Pure testable model for Google AI seat visibility (locking Ultra 2 permanently visible
/// at 0% allocation drain) and the 1-card-1-role meter routing pipeline.
enum LAAUsageRoutingModel {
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

    /// Builds the self-explanatory 5-node 1-card-1-role routing pipeline:
    /// `[Ultra 1 Active] -> [Pro Sub4 Overflow] | [Ultra 2 Reserved 0%]`,
    /// `[Claude Max Design]`, `[ZDR DS1214 Implementation]`.
    static func buildPipeline(
        items: [LAAUsageItem],
        priority: LAAUsagePriority?,
        now: Date
    ) -> LAAUsageRoutingPipeline {
        let googleAccounts = LAAUsageCardModel.accounts(items)
        let ultra1Item = googleAccounts.first { LAAWidgetUsageBuilder.googleAccountID(for: $0.id) == "ultra" }
        let ultra2Item = googleAccounts.first { LAAWidgetUsageBuilder.googleAccountID(for: $0.id) == "ultra2" }
        let sub4Item = googleAccounts.first { LAAWidgetUsageBuilder.googleAccountID(for: $0.id) == "sub4" }
        let claudeItem = LAAUsageCardModel.item("claude", in: items)

        let u1Role = seatRole(accountKey: "ultra", item: ultra1Item, priority: priority)
        let sub4Role = seatRole(accountKey: "sub4", item: sub4Item, priority: priority)
        let u2Role = seatRole(accountKey: "ultra2", item: ultra2Item, priority: priority)

        // Strict single focal teal surface: Ultra 1 when active, else Pro Sub4 if actively taking traffic.
        let sub4Focal = sub4Role == .active && u1Role != .active
        let u1Focal = !sub4Focal

        let u1Windows = LAAUsageCardModel.windows(provider: LAAWidgetUsageBuilder.ultraProviderID(seat: 1), item: ultra1Item, now: now)
        let sub4Windows = LAAUsageCardModel.windows(provider: "google-ai-pro-sub4", item: sub4Item, now: now)
        let u2Windows = LAAUsageCardModel.windows(provider: LAAWidgetUsageBuilder.ultraProviderID(seat: 2), item: ultra2Item, now: now)
        let claudeWindows = LAAUsageCardModel.windows(provider: "claude", item: claudeItem, now: now)
        let dsAmount = LAAUsageCardModel.amount(provider: "opengateway", items: items, now: now)

        let u1Metric = compactQuotaSummary(windows: u1Windows)
        let sub4Metric = compactQuotaSummary(windows: sub4Windows)
        let u2Metric = compactQuotaSummary(windows: u2Windows)
        let claudeMetric = compactQuotaSummary(windows: claudeWindows)

        let ultra1 = LAAUsageRoutingNode(
            id: .ultra1,
            number: "01",
            kicker: "PRIMARY",
            title: "Ultra 1",
            roleTag: u1Role == .active ? "Active" : u1Role.badgeText,
            allocationLabel: u1Role == .active ? "Active" : "Standby",
            metricPrimary: u1Metric.primary,
            metricSecondary: u1Metric.secondary,
            tone: quotaTone(windows: u1Windows, fallback: u1Role == .active ? .active : .overflow),
            isFocal: u1Focal,
            targetCardID: LAAWidgetUsageBuilder.googleGroup,
            receivesJa: "Work親・通常Chat・並列統括の主軸トラフィック",
            handsOffJa: "枠逼迫・超過時は Pro Sub4（02）へ自動退避",
            boundaryJa: "最優先のGoogle主枠。残量低下を検知すると自動で02へ逃がし、Ultra 2へは消費を流しません。"
        )

        let proSub4 = LAAUsageRoutingNode(
            id: .proSub4,
            number: "02",
            kicker: "OVERFLOW",
            title: "Pro Sub4",
            roleTag: sub4Role == .active ? "Active" : "Overflow",
            allocationLabel: sub4Role == .active ? "Active" : "Overflow",
            metricPrimary: sub4Metric.primary,
            metricSecondary: sub4Metric.secondary ?? "2027/01/21",
            tone: quotaTone(windows: sub4Windows, fallback: sub4Role == .active ? .active : .overflow),
            isFocal: sub4Focal,
            targetCardID: LAAWidgetUsageBuilder.googleGroup,
            receivesJa: "Ultra 1（01）の枠超過・並列バースト分",
            handsOffJa: "Ultra 1 回復後は自動で主軸へ復帰",
            boundaryJa: "2027/01/21 JST まで有効な退避プール。主枠の詰まりだけを吸収します。"
        )

        let ultra2 = LAAUsageRoutingNode(
            id: .ultra2,
            number: "03",
            kicker: "RESERVE",
            title: "Ultra 2",
            roleTag: u2Role == .reserved ? "Reserved 0%" : u2Role.badgeText,
            allocationLabel: u2Role == .reserved ? "0% Drain" : u2Role.badgeText,
            metricPrimary: u2Metric.primary,
            metricSecondary: u2Metric.secondary,
            tone: u2Role == .reserved ? .reserved : quotaTone(windows: u2Windows, fallback: .active),
            isFocal: false,
            targetCardID: LAAWidgetUsageBuilder.googleGroup,
            receivesJa: "自動配分 0%（自動ルーティング除外・待機保持）",
            handsOffJa: "手動解禁時のみ待機予備として切替",
            boundaryJa: "配分消費 0% の間も常時表示を維持し、5h・7d残量と特典メーターをそのまま監視できます。"
        )

        let claudeMax = LAAUsageRoutingNode(
            id: .claudeMax,
            number: "04",
            kicker: "DESIGN",
            title: "Claude Max",
            roleTag: "Design",
            allocationLabel: "Opus 5.6",
            metricPrimary: claudeMetric.primary,
            metricSecondary: claudeMetric.secondary,
            tone: quotaTone(windows: claudeWindows, fallback: .active),
            isFocal: false,
            targetCardID: "claude",
            receivesJa: "UI/UXデザイン・3D制作・視覚検収・中核設計",
            handsOffJa: "検収済み成果とデザイン評価票を親へ返却",
            boundaryJa: "Opus 5.6 サブエージェント専用枠。通常のWork親や単独長期Sessionには使いません。"
        )

        let dsMetricPrimary = dsAmount.amount ?? dsAmount.unreadLabel ?? LAAWidgetUsageBuilder.notFetched
        let dsTone: LAAUsageRoutingTone = {
            guard dsAmount.amount != nil else { return .unknown }
            switch LAAMeterLevel(remaining: dsAmount.fraction) {
            case .critical: return .critical
            case .caution: return .caution
            case .normal, .unknown: return .active
            }
        }()

        let zdrDS1214 = LAAUsageRoutingNode(
            id: .zdrDS1214,
            number: "05",
            kicker: "BUILD",
            title: "ZDR DS1214",
            roleTag: "Implementation",
            allocationLabel: "OpenGateway",
            metricPrimary: dsMetricPrimary,
            metricSecondary: "ZDR",
            tone: dsTone,
            isFocal: false,
            targetCardID: "opengateway",
            receivesJa: "定型実装・テスト・コード監査の非機密タスク",
            handsOffJa: "実装差分とテスト結果を親・Veritasへ提出",
            boundaryJa: "保持なし（ZDR）経路。機密データ・Brain・認証情報は送信せず公開コードのみ扱います。"
        )

        return LAAUsageRoutingPipeline(
            ultra1: ultra1,
            proSub4: proSub4,
            ultra2: ultra2,
            claudeMax: claudeMax,
            zdrDS1214: zdrDS1214
        )
    }

    private static func compactQuotaSummary(windows: [LAAUsageCardWindow]) -> (primary: String, secondary: String?) {
        let five = windows.first { $0.id == LAAWidgetUsageBuilder.Period.fiveHour.rawValue }?.remainingPercent
        let week = windows.first { $0.id == LAAWidgetUsageBuilder.Period.weekly.rawValue }?.remainingPercent
        switch (five, week) {
        case let (f?, w?):
            return ("5h \(LAAEmployeeUsageText.percent(f))", "7d \(LAAEmployeeUsageText.percent(w))")
        case let (f?, nil):
            return ("5h \(LAAEmployeeUsageText.percent(f))", nil)
        case let (nil, w?):
            return ("7d \(LAAEmployeeUsageText.percent(w))", nil)
        case (nil, nil):
            return (LAAWidgetUsageBuilder.notFetched, nil)
        }
    }

    private static func quotaTone(windows: [LAAUsageCardWindow], fallback: LAAUsageRoutingTone) -> LAAUsageRoutingTone {
        let known = windows
            .filter { $0.id == LAAWidgetUsageBuilder.Period.fiveHour.rawValue || $0.id == LAAWidgetUsageBuilder.Period.weekly.rawValue }
            .compactMap(\.remainingPercent)
        guard let lowest = known.min() else { return .unknown }
        switch LAAMeterLevel(remainingPercent: lowest) {
        case .critical: return .critical
        case .caution: return .caution
        case .normal, .unknown: return fallback
        }
    }
}

// MARK: - Orthogonal r=8 Flow Connectors

/// Tracks the horizontal center of each top-row routing card in the pipeline coordinate space
/// so `LAAOrthogonalForkRail` starts its stem directly beneath the active dispatch card (Iris H1).
private struct LAAFlowNodeCentersKey: PreferenceKey {
    static let defaultValue: [LAAUsageRoutingNodeID: CGFloat] = [:]

    static func reduce(value: inout [LAAUsageRoutingNodeID: CGFloat], nextValue: () -> [LAAUsageRoutingNodeID: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Straight horizontal or vertical teal arrow matching Console's `1.5pt` flow connector grammar.
struct LAAFlowArrowConnector: View {
    enum Axis { case horizontal, vertical }
    let axis: Axis
    let label: String?
    var color: Color = LAAColor.link

    var body: some View {
        switch axis {
        case .horizontal:
            VStack(spacing: LAASpace.s4) {
                if let label {
                    Text(verbatim: label)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .fixedSize()
                }
                HorizontalArrowShape()
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 24, height: 12)
            }
            .accessibilityHidden(true)
        case .vertical:
            HStack(spacing: LAASpace.s8) {
                VerticalArrowShape()
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 12, height: 22)
                if let label {
                    Text(verbatim: label)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                        .foregroundStyle(color)
                        .lineLimit(1)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private struct HorizontalArrowShape: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let midY = rect.midY
            let tipX = rect.maxX - 1
            p.move(to: CGPoint(x: rect.minX, y: midY))
            p.addLine(to: CGPoint(x: tipX, y: midY))
            p.move(to: CGPoint(x: tipX - 5, y: midY - 4.5))
            p.addLine(to: CGPoint(x: tipX, y: midY))
            p.addLine(to: CGPoint(x: tipX - 5, y: midY + 4.5))
            return p
        }
    }

    private struct VerticalArrowShape: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let midX = rect.midX
            let tipY = rect.maxY - 1
            p.move(to: CGPoint(x: midX, y: rect.minY))
            p.addLine(to: CGPoint(x: midX, y: tipY))
            p.move(to: CGPoint(x: midX - 4.5, y: tipY - 5))
            p.addLine(to: CGPoint(x: midX, y: tipY))
            p.addLine(to: CGPoint(x: midX + 4.5, y: tipY - 5))
            return p
        }
    }
}

/// Orthogonal `r=8` (`LAARadius.medium`) fork rail routing from the active Google pool card's
/// exact center X (`Ultra 1`, or `Pro Sub4` when active) down into the two specialist execution
/// cards (`Claude Max` & `ZDR DS1214`). Never originates from `Ultra 2` reserve (Iris H1).
struct LAAOrthogonalForkRail: View {
    let color: Color
    var measuredStemX: CGFloat? = nil
    var fallbackStemFraction: CGFloat = 0.23
    var leftTargetFraction: CGFloat = 0.25
    var rightTargetFraction: CGFloat = 0.75

    /// Pure clamped stem X resolver shared by drawing and unit tests.
    static func resolvedStemX(
        measured: CGFloat?,
        width: CGFloat,
        fallbackFraction: CGFloat
    ) -> CGFloat {
        guard width > 0 else { return 0 }
        let raw = measured ?? (width * fallbackFraction)
        let inset = min(12, width * 0.1)
        return min(max(raw, inset), width - inset)
    }

    /// Fallback stem fraction for the active dispatch card before GeometryReader measures pixels.
    static func fallbackFraction(for source: LAAUsageRoutingNodeID, wide: Bool) -> CGFloat {
        switch (source, wide) {
        case (.ultra1, true): 0.155
        case (.proSub4, true): 0.49
        case (.ultra1, false): 0.23
        case (.proSub4, false): 0.77
        default: wide ? 0.155 : 0.23
        }
    }

    var body: some View {
        ForkRailShape(
            cornerRadius: LAARadius.medium,
            measuredStemX: measuredStemX,
            fallbackStemFraction: fallbackStemFraction,
            leftTargetFraction: leftTargetFraction,
            rightTargetFraction: rightTargetFraction
        )
        .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .frame(height: 28)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private struct ForkRailShape: Shape {
        let cornerRadius: CGFloat
        let measuredStemX: CGFloat?
        let fallbackStemFraction: CGFloat
        let leftTargetFraction: CGFloat
        let rightTargetFraction: CGFloat

        func path(in rect: CGRect) -> Path {
            var p = Path()
            let stemX = LAAOrthogonalForkRail.resolvedStemX(
                measured: measuredStemX,
                width: rect.width,
                fallbackFraction: fallbackStemFraction
            )
            let midY = rect.midY
            let leftX = rect.minX + rect.width * leftTargetFraction
            let rightX = rect.minX + rect.width * rightTargetFraction
            let maxVertR = min(midY - rect.minY, rect.maxY - midY)

            // Stem descending directly from the active card's bottom center.
            p.move(to: CGPoint(x: stemX, y: rect.minY))
            p.addLine(to: CGPoint(x: stemX, y: midY))

            // Draw each orthogonal r=8 branch cleanly regardless of whether targetX is left, right, or aligned with stemX.
            for targetX in [leftX, rightX] {
                let dx = targetX - stemX
                if abs(dx) < 3 {
                    p.move(to: CGPoint(x: stemX, y: midY))
                    p.addLine(to: CGPoint(x: targetX, y: rect.maxY - 1))
                } else {
                    let r = min(cornerRadius, maxVertR, abs(dx) / 2)
                    let sign: CGFloat = dx > 0 ? 1 : -1
                    p.move(to: CGPoint(x: stemX, y: midY))
                    p.addLine(to: CGPoint(x: targetX - sign * r, y: midY))
                    p.addArc(
                        tangent1End: CGPoint(x: targetX, y: midY),
                        tangent2End: CGPoint(x: targetX, y: rect.maxY - 1),
                        radius: r
                    )
                    p.addLine(to: CGPoint(x: targetX, y: rect.maxY - 1))
                }
                // Open arrowhead
                p.move(to: CGPoint(x: targetX - 4, y: rect.maxY - 5.5))
                p.addLine(to: CGPoint(x: targetX, y: rect.maxY - 1))
                p.addLine(to: CGPoint(x: targetX + 4, y: rect.maxY - 5.5))
            }
            return p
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

// MARK: - 1-Card-1-Role Meter Routing Flow View

/// Public-launch-grade 1-Card-1-Role meter routing architecture diagram sitting directly on paper
/// (`LAAColor.background`) with top/bottom hairline rules (zero nested cards, single teal focal node).
struct LAAUsageRoutingFlowView: View {
    let pipeline: LAAUsageRoutingPipeline
    @Binding var selectedNodeID: LAAUsageRoutingNodeID?

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaDesktop) private var desktop
    @State private var nodeCenters: [LAAUsageRoutingNodeID: CGFloat] = [:]

    private let flowSpace = "laa.usage.flow.grid"

    private var wideLayout: Bool {
        !typeSize.isAccessibilitySize && (desktop || sizeClass == .regular)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            Rectangle().fill(LAAColor.text).frame(height: LAAStroke.rule)
                .accessibilityHidden(true)

            headerRow

            if typeSize.isAccessibilitySize {
                accessibilityStackLayout
            } else if wideLayout {
                widePipelineLayout
            } else {
                compactPipelineLayout
            }

            if let selectedID = selectedNodeID {
                inspector(for: pipeline.node(for: selectedID))
                    .transition(.opacity)
            }

            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
        }
        .padding(.vertical, LAASpace.s4)
        .coordinateSpace(name: flowSpace)
        .onPreferenceChange(LAAFlowNodeCentersKey.self) { centers in
            if centers != nodeCenters {
                nodeCenters = centers
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.routingFlow")
    }

    private var headerRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                sectionLabel
                Spacer(minLength: LAASpace.s8)
                legendRow
            }
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                sectionLabel
                legendRow
            }
        }
    }

    private var sectionLabel: some View {
        Text(verbatim: "ROUTING FLOW")
            .laaTextStyle(.section)
            .tracking(1.1)
            .foregroundStyle(LAAColor.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private var legendRow: some View {
        HStack(spacing: LAASpace.s12) {
            legendItem(tone: .active, label: "Active")
            legendItem(tone: .overflow, label: "Overflow")
            legendItem(tone: .reserved, label: "Reserved 0%")
        }
    }

    private func legendItem(tone: LAAUsageRoutingTone, label: String) -> some View {
        HStack(spacing: LAASpace.s4) {
            statusGlyph(for: tone, onFocal: false)
            Text(verbatim: label)
                .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(1)
        }
    }

    // MARK: Layouts

    private var widePipelineLayout: some View {
        let source = pipeline.activeDispatchSource
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                measuredRoleCard(pipeline.ultra1)
                LAAFlowArrowConnector(axis: .horizontal, label: "Overflow")
                measuredRoleCard(pipeline.proSub4)
                LAAReserveIsolationRule(orientation: .vertical)
                    .frame(height: 84)
                    .padding(.horizontal, LAASpace.s4)
                roleCard(pipeline.ultra2)
            }

            LAAOrthogonalForkRail(
                color: LAAColor.link,
                measuredStemX: nodeCenters[source],
                fallbackStemFraction: LAAOrthogonalForkRail.fallbackFraction(for: source, wide: true)
            )
            .padding(.vertical, LAASpace.s4)

            HStack(alignment: .top, spacing: LAASpace.s12) {
                roleCard(pipeline.claudeMax)
                roleCard(pipeline.zdrDS1214)
            }
        }
    }

    /// Compact iPhone layout (Iris H1): Active orchestration (`Ultra 1 -> Pro Sub4`) feeds
    /// specialist execution (`Claude Max`, `ZDR DS1214`) directly from the active card's stem,
    /// while `Ultra 2` sits below the dashed `RESERVE · 0% DRAIN` boundary with zero connectors
    /// entering or leaving the reserve.
    private var compactPipelineLayout: some View {
        let source = pipeline.activeDispatchSource
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                measuredRoleCard(pipeline.ultra1)
                LAAFlowArrowConnector(axis: .horizontal, label: nil)
                measuredRoleCard(pipeline.proSub4)
            }

            LAAOrthogonalForkRail(
                color: LAAColor.link,
                measuredStemX: nodeCenters[source],
                fallbackStemFraction: LAAOrthogonalForkRail.fallbackFraction(for: source, wide: false)
            )

            HStack(alignment: .top, spacing: LAASpace.s8) {
                roleCard(pipeline.claudeMax)
                roleCard(pipeline.zdrDS1214)
            }

            LAAReserveIsolationRule(orientation: .horizontal)
                .padding(.top, LAASpace.s4)

            compactReserveStrip(pipeline.ultra2)
        }
    }

    private var accessibilityStackLayout: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            roleCard(pipeline.ultra1)
            LAAFlowArrowConnector(axis: .vertical, label: "Overflow")
                .padding(.leading, LAASpace.s16)
            roleCard(pipeline.proSub4)

            // Iris HF1: Detach specialists from Pro Sub4 so Pro Sub4 never appears to feed Claude Max;
            // caption explicitly names the active dispatch origin (`From 01 Ultra 1`) above a short teal stem.
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                HStack(alignment: .center, spacing: LAASpace.s8) {
                    Text(verbatim: pipeline.specialistSourceCaption)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .semibold)
                        .foregroundStyle(LAAColor.link)
                        .fixedSize()
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(height: LAAStroke.rule)
                        .accessibilityHidden(true)
                }
                LAAFlowArrowConnector(axis: .vertical, label: nil)
                    .padding(.leading, LAASpace.s16)
            }
            .padding(.top, LAASpace.s8)

            roleCard(pipeline.claudeMax)
            roleCard(pipeline.zdrDS1214)
            LAAReserveIsolationRule(orientation: .horizontal)
                .padding(.top, LAASpace.s4)
            roleCard(pipeline.ultra2)
        }
    }

    private func measuredRoleCard(_ node: LAAUsageRoutingNode) -> some View {
        roleCard(node)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: LAAFlowNodeCentersKey.self,
                        value: [node.id: proxy.frame(in: .named(flowSpace)).midX]
                    )
                }
            }
    }

    // MARK: Single Role Cards (H4: >= 12pt unscaled text; H5: 1pt outer ring at 2pt offset on selected teal focal)

    private func roleCard(_ node: LAAUsageRoutingNode) -> some View {
        let selected = selectedNodeID == node.id
        let shape = RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
        let fillColor: Color = node.isFocal
            ? LAAColor.ownBubble
            : (selected ? LAAColor.selectionFill : LAAColor.surface)
        let borderColor: Color = node.isFocal
            ? LAAColor.ownBubble
            : (selected ? LAAColor.link : LAAColor.separator)
        let primaryInk: Color = node.isFocal ? LAAColor.ownBubbleText : LAAColor.text
        let mutedInk: Color = node.isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.secondaryText
        let numberInk: Color = node.isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.link

        return Button {
            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                selectedNodeID = selected ? nil : node.id
            }
        } label: {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                HStack(alignment: .center, spacing: LAASpace.s4) {
                    Text(verbatim: node.number)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(numberInk)
                    Text(verbatim: node.kicker)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                        .foregroundStyle(mutedInk)
                        .lineLimit(1)
                    Spacer(minLength: LAASpace.s4)
                    statusGlyph(for: node.tone, onFocal: node.isFocal)
                }

                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: node.title)
                        .laaFont(LAAComponentToken.ProviderCard.headerName, weight: .medium)
                        .foregroundStyle(primaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: node.roleTag)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                        .foregroundStyle(node.isFocal ? LAAColor.ownBubbleText : toneForeground(node.tone))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Rectangle()
                    .fill(node.isFocal ? LAAColor.decorativeTan.opacity(0.75) : LAAColor.separator)
                    .frame(height: LAAStroke.rule)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                        Text(verbatim: node.metricPrimary)
                            .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                            .monospacedDigit()
                            .foregroundStyle(primaryInk)
                            .fixedSize()
                        if let secondary = node.metricSecondary {
                            Spacer(minLength: LAASpace.s4)
                            Text(verbatim: secondary)
                                .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                                .monospacedDigit()
                                .foregroundStyle(mutedInk)
                                .fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: node.metricPrimary)
                            .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                            .monospacedDigit()
                            .foregroundStyle(primaryInk)
                        if let secondary = node.metricSecondary {
                            Text(verbatim: secondary)
                                .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                                .monospacedDigit()
                                .foregroundStyle(mutedInk)
                        }
                    }
                }
            }
            .padding(LAASpace.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fillColor, in: shape)
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: selected && !node.isFocal ? LAAStroke.ruleStrong : LAAStroke.rule)
                    .allowsHitTesting(false)
            }
            .overlay {
                if selected && node.isFocal {
                    RoundedRectangle(cornerRadius: LAARadius.medium + 2, style: .continuous)
                        .strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule)
                        .padding(-3)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(node.number) \(node.title), \(node.roleTag)"))
        .accessibilityValue(Text(verbatim: [node.metricPrimary, node.metricSecondary].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("laa.usage.flow.\(node.id.rawValue)")
    }

    /// Compact horizontal reserve strip on iPhone placed cleanly below the specialist lane
    /// so zero routing arrows enter or exit the 0% drain vault.
    private func compactReserveStrip(_ node: LAAUsageRoutingNode) -> some View {
        let selected = selectedNodeID == node.id
        let shape = RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
        return Button {
            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                selectedNodeID = selected ? nil : node.id
            }
        } label: {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                Text(verbatim: node.number)
                    .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                statusGlyph(for: node.tone, onFocal: false)
                Text(verbatim: node.title)
                    .laaFont(LAAComponentToken.ProviderCard.headerName, weight: .medium)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: node.roleTag)
                    .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                    .foregroundStyle(LAAColor.secondaryText)
                    .padding(.horizontal, LAASpace.s8)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                            .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                    }
                Spacer(minLength: LAASpace.s4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: node.metricPrimary)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                    if let secondary = node.metricSecondary {
                        Text(verbatim: secondary)
                            .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
            }
            .padding(.horizontal, LAASpace.s12)
            .padding(.vertical, LAASpace.s8)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .background(selected ? LAAColor.selectionFill : LAAColor.surface, in: shape)
            .overlay {
                shape.strokeBorder(selected ? LAAColor.link : LAAColor.separator, lineWidth: selected ? LAAStroke.ruleStrong : LAAStroke.rule)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(node.number) \(node.title), \(node.roleTag)"))
        .accessibilityValue(Text(verbatim: [node.metricPrimary, node.metricSecondary].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("laa.usage.flow.\(node.id.rawValue)")
    }

    // MARK: Inline Paper Inspector (Zero Nested Cards)

    private func inspector(for node: LAAUsageRoutingNode) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)

            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: "\(node.number) · \(node.title)")
                    .laaTextStyle(.secondary)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: node.allocationLabel)
                    .laaFont(LAAComponentToken.ProviderCard.windowLabel)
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

            handoffRow(label: "受ける", value: node.receivesJa)
            handoffRow(label: "渡す", value: node.handsOffJa)

            HStack(alignment: .top, spacing: LAASpace.s8) {
                Rectangle()
                    .fill(node.tone == .reserved ? LAAColor.decorativeTan : LAAColor.attention)
                    .frame(width: 2)
                Text(verbatim: node.boundaryJa)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, LAASpace.s4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.flow.inspector")
    }

    private func handoffRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
            Text(verbatim: label)
                .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .medium)
                .foregroundStyle(LAAColor.link)
                .frame(width: 44, alignment: .leading)
            Text(verbatim: value)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Shape-Coded State Glyphs (Color Never Alone)

    @ViewBuilder
    private func statusGlyph(for tone: LAAUsageRoutingTone, onFocal: Bool) -> some View {
        let color: Color = onFocal ? LAAColor.ownBubbleText : toneForeground(tone)
        switch tone {
        case .active:
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        case .overflow:
            Circle()
                .strokeBorder(color, lineWidth: 1.5)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        case .reserved:
            Rectangle()
                .strokeBorder(color, lineWidth: 1.5)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        case .caution, .critical:
            TriangleShape()
                .fill(color)
                .frame(width: 8, height: 7)
                .accessibilityHidden(true)
        case .unknown:
            Circle()
                .strokeBorder(LAAColor.secondaryText, lineWidth: 1.5)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        }
    }

    private func toneForeground(_ tone: LAAUsageRoutingTone) -> Color {
        switch tone {
        case .active: LAAColor.link
        case .overflow: LAAColor.secondaryText
        case .reserved: LAAColor.secondaryText
        case .caution: LAAColor.caution
        case .critical: LAAColor.critical
        case .unknown: LAAColor.secondaryText
        }
    }

    private struct TriangleShape: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
            return p
        }
    }
}
#endif
