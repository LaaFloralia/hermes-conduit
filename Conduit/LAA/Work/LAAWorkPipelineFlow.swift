#if LAA_BUILD
import CoreGraphics
import Foundation
import LAAKit
import SwiftUI

// MARK: - Stage model

/// The five single-purpose stages of Hortensia's Work execution pipeline:
/// `01 Owner Intake` → `02 Quota Router` → `03 Active Swarms` → `04 Veritas Gate` → `05 TestFlight`.
enum LAAWorkPipelineStage: Int, CaseIterable, Identifiable, Sendable {
    case intake = 0
    case router = 1
    case swarms = 2
    case veritas = 3
    case release = 4

    var id: Int { rawValue }

    var numeral: String {
        switch self {
        case .intake: "01"
        case .router: "02"
        case .swarms: "03"
        case .veritas: "04"
        case .release: "05"
        }
    }

    var compactTitle: String {
        switch self {
        case .intake: "Owner Intake"
        case .router: "Router"
        case .swarms: "Swarms"
        case .veritas: "Veritas"
        case .release: "Release"
        }
    }

    var shortTitle: String {
        switch self {
        case .intake: "Intake"
        case .router: "Router"
        case .swarms: "Swarms"
        case .veritas: "Veritas"
        case .release: "Release"
        }
    }

    var desktopTitle: String {
        switch self {
        case .intake: "Owner Intake"
        case .router: "Quota Router"
        case .swarms: "Active Swarms"
        case .veritas: "Veritas Gate"
        case .release: "TestFlight"
        }
    }

    var icon: LAAIcon {
        switch self {
        case .intake: .decision
        case .router: .model
        case .swarms: .group
        case .veritas: .clipboard
        case .release: .iphone
        }
    }
}

/// Visual tone for one pipeline card.
/// Shape and colour always travel together; non-focal cards sit on `LAAColor.surface`
/// while the single stage in control now uses the shared `component.roleFlow` teal focal surface.
enum LAAWorkPipelineCardTone: Equatable, Sendable {
    case idle
    case active
    case attention
    case error

    var metricColor: Color {
        switch self {
        case .idle: LAAColor.secondaryText
        case .active: LAAColor.link
        case .attention: LAAColor.attention
        case .error: LAAColor.end
        }
    }

    var showsAttentionSpine: Bool {
        self == .attention
    }
}

// MARK: - Pure orthogonal layout geometry

/// Pure, unit-testable layout engine for the 5-card `component.roleFlow` pipeline.
///
/// - iPhone (`desktop == false`): 3-tier Z-flow with zero horizontal scroll:
///   - Tier 1 (`01`): full-width top card (48pt)
///   - Tier 2 (`02`, `03`, `04`): three equal middle cards (88pt, identical `midY`)
///   - Tier 3 (`05`): full-width bottom card (48pt, strictly below `03`)
/// - Mac (`desktop == true`): single full-width row (`01`..`05`, 72pt visual × `scale`),
///   gracefully falling back to the 3-tier Z-flow if the available width is narrower than
///   the minimum single-row threshold.
struct LAAWorkPipelineGeometry: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case zFlow
        case singleRow
    }

    enum Orientation: Equatable, Sendable {
        case horizontal
        case vertical
    }

    struct Connector: Equatable, Sendable {
        let from: LAAWorkPipelineStage
        let to: LAAWorkPipelineStage
        let orientation: Orientation
        let start: CGPoint
        let end: CGPoint
        let arrowTip: CGPoint
        let wingLength: CGFloat
        let wingHalfSpread: CGFloat

        /// Every connector in both modes is strictly orthogonal (pure horizontal or vertical).
        var isOrthogonal: Bool {
            abs(start.x - end.x) < 0.001 || abs(start.y - end.y) < 0.001
        }
    }

    static let compactTierHeight: CGFloat = 48
    static let compactMiddleHeight: CGFloat = 88
    static let desktopRowHeight: CGFloat = 72
    static let desktopMinNormalWidth: CGFloat = 108
    static let desktopPreferredReleaseWidth: CGFloat = 224
    static let desktopMinReleaseWidth: CGFloat = 120
    static let desktopLaneHeight: CGFloat = 28
    /// Shared `component.roleFlow` corner radius (`r = 8`, matching Usage & Today).
    static let cardCornerRadius: CGFloat = LAARadius.medium
    /// Shared `component.roleFlow` forward connector thickness (`1.5pt`, matching Usage & Today).
    static let connectorLineWidth: CGFloat = LAAStroke.icon
    static let arrowTipInset: CGFloat = 1
    static let arrowWingLength: CGFloat = 5
    static let arrowWingHalfSpread: CGFloat = 4.5

    let mode: Mode
    let width: CGFloat
    let totalHeight: CGFloat
    let frames: [CGRect]
    let connectors: [Connector]

    func frame(for stage: LAAWorkPipelineStage) -> CGRect {
        frames[stage.rawValue]
    }

    init(width: CGFloat, scale: CGFloat = 1, desktop: Bool) {
        let safeWidth = max(0, width)
        let safeScale = max(0.5, scale)
        let gap = CGFloat(LAASpace.s16) * safeScale
        let tipInset = Self.arrowTipInset * safeScale
        let wingLen = Self.arrowWingLength * safeScale
        let wingSpread = Self.arrowWingHalfSpread * safeScale

        let minNormal = Self.desktopMinNormalWidth * safeScale
        let minRelease = Self.desktopMinReleaseWidth * safeScale
        let preferredRelease = Self.desktopPreferredReleaseWidth * safeScale
        let singleRowAvail = safeWidth - 4 * gap
        let fitsSingleRow = desktop && singleRowAvail >= 4 * minNormal + minRelease

        if fitsSingleRow {
            let rowH = Self.desktopRowHeight * safeScale
            let w05 = min(preferredRelease, max(minRelease, singleRowAvail - 4 * minNormal))
            let wNormal = max(0, (singleRowAvail - w05) / 4)

            var rects: [CGRect] = []
            rects.reserveCapacity(5)
            var cursorX: CGFloat = 0
            for index in 0..<5 {
                let w = index == 4 ? w05 : wNormal
                rects.append(CGRect(x: cursorX, y: 0, width: w, height: rowH))
                cursorX += w + gap
            }

            var links: [Connector] = []
            links.reserveCapacity(4)
            for index in 0..<4 {
                let lhs = rects[index]
                let rhs = rects[index + 1]
                let y = lhs.midY
                let start = CGPoint(x: lhs.maxX, y: y)
                let end = CGPoint(x: rhs.minX, y: y)
                let tip = CGPoint(x: end.x - tipInset, y: y)
                links.append(Connector(
                    from: LAAWorkPipelineStage(rawValue: index)!,
                    to: LAAWorkPipelineStage(rawValue: index + 1)!,
                    orientation: .horizontal,
                    start: start,
                    end: end,
                    arrowTip: tip,
                    wingLength: wingLen,
                    wingHalfSpread: wingSpread
                ))
            }

            self.mode = .singleRow
            self.width = safeWidth
            self.totalHeight = rowH
            self.frames = rects
            self.connectors = links
        } else {
            let rowSmall = Self.compactTierHeight * safeScale
            let rowMid = Self.compactMiddleHeight * safeScale
            let midWidth = max(0, (safeWidth - 2 * gap) / 3)

            let y0: CGFloat = 0
            let y1 = rowSmall + gap
            let y2 = y1 + rowMid + gap

            let r0 = CGRect(x: 0, y: y0, width: safeWidth, height: rowSmall)
            let r1 = CGRect(x: 0, y: y1, width: midWidth, height: rowMid)
            let r2 = CGRect(x: midWidth + gap, y: y1, width: midWidth, height: rowMid)
            let r3 = CGRect(x: 2 * (midWidth + gap), y: y1, width: midWidth, height: rowMid)
            let r4 = CGRect(x: 0, y: y2, width: safeWidth, height: rowSmall)

            // Straight perpendicular connectors with open arrowheads (zero elbows crossing unrelated cards):
            // 01 -> 02 drops at card 02's centre x; 02 -> 03 -> 04 runs at middle row midY;
            // 04 -> 05 drops at card 04's centre x.
            let c01 = Connector(
                from: .intake,
                to: .router,
                orientation: .vertical,
                start: CGPoint(x: r1.midX, y: r0.maxY),
                end: CGPoint(x: r1.midX, y: r1.minY),
                arrowTip: CGPoint(x: r1.midX, y: r1.minY - tipInset),
                wingLength: wingLen,
                wingHalfSpread: wingSpread
            )
            let c12 = Connector(
                from: .router,
                to: .swarms,
                orientation: .horizontal,
                start: CGPoint(x: r1.maxX, y: r1.midY),
                end: CGPoint(x: r2.minX, y: r2.midY),
                arrowTip: CGPoint(x: r2.minX - tipInset, y: r2.midY),
                wingLength: wingLen,
                wingHalfSpread: wingSpread
            )
            let c23 = Connector(
                from: .swarms,
                to: .veritas,
                orientation: .horizontal,
                start: CGPoint(x: r2.maxX, y: r2.midY),
                end: CGPoint(x: r3.minX, y: r3.midY),
                arrowTip: CGPoint(x: r3.minX - tipInset, y: r3.midY),
                wingLength: wingLen,
                wingHalfSpread: wingSpread
            )
            let c34 = Connector(
                from: .veritas,
                to: .release,
                orientation: .vertical,
                start: CGPoint(x: r3.midX, y: r3.maxY),
                end: CGPoint(x: r3.midX, y: r4.minY),
                arrowTip: CGPoint(x: r3.midX, y: r4.minY - tipInset),
                wingLength: wingLen,
                wingHalfSpread: wingSpread
            )

            self.mode = .zFlow
            self.width = safeWidth
            self.totalHeight = y2 + rowSmall
            self.frames = [r0, r1, r2, r3, r4]
            self.connectors = [c01, c12, c23, c34]
        }
    }
}

// MARK: - Pipeline presentation helpers

struct LAAWorkPipelineMetric: Equatable, Sendable {
    let full: String
    let narrow: String
    let tone: LAAWorkPipelineCardTone
    let accessibilityValue: String
}

/// Pure, unit-testable card state and metric derivation for all five pipeline stages.
/// Card text stays strictly English; Japanese descriptions stay in accessibility values and sheets.
enum LAAWorkPipelinePresentation {
    /// Above `.xLarge`, cards 02-04 would overflow vertically in the 3-column Z-flow;
    /// switch cleanly to a vertical 5-card `r=8` pipeline stack in strict causal order
    /// (`01 Owner Intake` → `02 Quota Router` → `03 Active Swarms` → `04 Veritas Gate` → `05 TestFlight`)
    /// with `1.5pt` vertical teal open-arrowhead connectors and the single active teal focal stage (Iris HF2).
    static func usesFallbackLayout(for typeSize: DynamicTypeSize) -> Bool {
        typeSize > .xLarge
    }

    /// Deterministic single focal teal stage ("the stage in control now", Iris `component.roleFlow`):
    /// `.swarms` when running sessions/swarms > 0, else `.veritas` when awaiting review > 0,
    /// else `.intake` when waiting owner decisions > 0, else `.router` (orchestrator fallback).
    static func focalStage(
        runningSessions: Int,
        activeDotsCount: Int = 0,
        veritasTally: LAAWorkReviewerTally,
        veritasSnapshot: LAAReviewerSnapshot?,
        waitingOwnerDecisions: Int,
        boardLoaded: Bool
    ) -> LAAWorkPipelineStage {
        if runningSessions > 0 || activeDotsCount > 0 {
            return .swarms
        }
        if veritasTally.verifying > 0 || veritasTally.queued > 0 || veritasSnapshot?.state == "running" {
            return .veritas
        }
        if boardLoaded && waitingOwnerDecisions > 0 {
            return .intake
        }
        return .router
    }

    // MARK: 01 Owner Intake

    /// Uses the Decisions board snapshot (`LAADecisionBoard.count`, same source as the Decisions tab badge).
    /// Never reports `Clear` when the board has not loaded yet.
    static func intake(boardCount: Int?, isLoaded: Bool) -> LAAWorkPipelineMetric {
        guard isLoaded, let count = boardCount else {
            return LAAWorkPipelineMetric(
                full: "—",
                narrow: "—",
                tone: .idle,
                accessibilityValue: "確認中"
            )
        }
        if count > 0 {
            return LAAWorkPipelineMetric(
                full: "\(count) Waiting",
                narrow: "\(count) Wait",
                tone: .attention,
                accessibilityValue: "社長の確認待ち \(count)件"
            )
        }
        return LAAWorkPipelineMetric(
            full: "Clear",
            narrow: "Clear",
            tone: .idle,
            accessibilityValue: "確認待ちなし"
        )
    }

    // MARK: 02 Quota Router

    /// Precedence: active Google route/failover -> fresh Web now -> all exhausted -> preferred seat -> `—`.
    static func router(compute: LAAReviewerSnapshot.Compute?, now: Date = Date()) -> LAAWorkPipelineMetric {
        guard let compute else {
            return LAAWorkPipelineMetric(
                full: "—",
                narrow: "—",
                tone: .idle,
                accessibilityValue: LAAWorkComputePresentation.accessibilityValue(nil, now: now)
            )
        }
        let accessibility = LAAWorkComputePresentation.accessibilityValue(compute, now: now)
        let google = compute.google
        let preferred = LAAWorkComputePresentation.effectivePreferred(google)
        let active = LAAWorkComputePresentation.normalizeAccount(google?.active)

        if let preferred, let active, active != preferred {
            let full = "\(LAAWorkComputePresentation.accountName(preferred)) → \(LAAWorkComputePresentation.arrowTarget(active))"
            let narrow = "\(LAAWorkComputePresentation.shortAccountName(preferred)) → \(LAAWorkComputePresentation.narrowArrowTarget(active))"
            return LAAWorkPipelineMetric(full: full, narrow: narrow, tone: .active, accessibilityValue: accessibility)
        }
        if let active {
            return LAAWorkPipelineMetric(
                full: LAAWorkComputePresentation.accountName(active),
                narrow: LAAWorkComputePresentation.shortAccountName(active),
                tone: .active,
                accessibilityValue: accessibility
            )
        }
        if let web = compute.web,
           web.accounts.contains(where: { LAAWorkComputePresentation.webState($0, webFresh: web.fresh, now: now) == .now }) {
            return LAAWorkPipelineMetric(full: "Web Now", narrow: "Web", tone: .active, accessibilityValue: accessibility)
        }
        if LAAWorkComputePresentation.allExhausted(google) {
            return LAAWorkPipelineMetric(full: "Ultra Limited", narrow: "Limited", tone: .attention, accessibilityValue: accessibility)
        }
        if let preferred {
            return LAAWorkPipelineMetric(
                full: LAAWorkComputePresentation.accountName(preferred),
                narrow: LAAWorkComputePresentation.shortAccountName(preferred),
                tone: .idle,
                accessibilityValue: accessibility
            )
        }
        return LAAWorkPipelineMetric(full: "—", narrow: "—", tone: .idle, accessibilityValue: accessibility)
    }

    // MARK: 03 Active Swarms

    static func activeDotsCount(in snapshot: LAAWorkDotsSnapshot?) -> Int? {
        guard let snapshot else { return nil }
        let activeStates: Set<LAAWorkDotsSeatState> = [.running, .waiting, .submitting, .busyExternal, .reserved]
        return LAAWorkDotsSeatID.allCases.filter { activeStates.contains(snapshot.seat(for: $0).state) }.count
    }

    static func swarms(
        runningSessions: Int,
        dotsPoll: LAAWorkDotsPollState,
        hasLoadedSessions: Bool
    ) -> LAAWorkPipelineMetric {
        let count = max(0, runningSessions)
        let dotsSnapshot = dotsPoll.snapshot
        let activeDots = activeDotsCount(in: dotsSnapshot)

        let full: String
        let narrow: String
        if !hasLoadedSessions && dotsSnapshot == nil && count == 0 {
            full = "—"
            narrow = "—"
        } else if let activeDots {
            full = "\(count) · Dots \(activeDots)/2"
            narrow = "\(count) · D\(activeDots)/2"
        } else {
            full = "\(count) · Dots —"
            narrow = "\(count) · D—"
        }

        let tone: LAAWorkPipelineCardTone
        if let dotsSnapshot {
            let states = LAAWorkDotsSeatID.allCases.map { dotsSnapshot.seat(for: $0).state }
            if states.contains(.submissionUncertain) || states.contains(.submitting) || states.contains(.busyExternal) {
                tone = .attention
            } else if states.contains(.stale) || states.allSatisfy({ $0 == .unavailable || $0 == .unknown }) {
                tone = count > 0 ? .active : .error
            } else if count > 0 || (activeDots ?? 0) > 0 {
                tone = .active
            } else {
                tone = .idle
            }
        } else if count > 0 {
            tone = .active
        } else if dotsPoll.failure != nil {
            tone = .error
        } else {
            tone = .idle
        }

        let dotsText = activeDots.map { "Dots \($0)/2 稼働" } ?? "Dots 未取得"
        return LAAWorkPipelineMetric(
            full: full,
            narrow: narrow,
            tone: tone,
            accessibilityValue: "実行中 \(count)件、\(dotsText)"
        )
    }

    // MARK: 04 Veritas Gate

    /// Precedence: needs owner -> verifying -> rework -> snapshot state word.
    /// Omits `▲` from text because the card state mark already carries the shape.
    static func veritas(
        snapshot: LAAReviewerSnapshot?,
        tally: LAAWorkReviewerTally,
        loading: Bool
    ) -> LAAWorkPipelineMetric {
        if tally.needsOwner > 0 {
            let label = "Decision \(tally.needsOwner)"
            return LAAWorkPipelineMetric(
                full: label,
                narrow: label,
                tone: .attention,
                accessibilityValue: "要確認 \(tally.needsOwner)件"
            )
        }
        if tally.verifying > 0 {
            let label = "Verifying \(tally.verifying)"
            return LAAWorkPipelineMetric(
                full: label,
                narrow: label,
                tone: .active,
                accessibilityValue: "検収中 \(tally.verifying)件"
            )
        }
        if snapshot?.state == "running" {
            let word = LAAWorkReviewerCopy.stateWord(snapshot, loading: loading)
            return LAAWorkPipelineMetric(
                full: word.text,
                narrow: word.text,
                tone: .active,
                accessibilityValue: "検収中"
            )
        }
        if tally.rework > 0 {
            let label = "Rework \(tally.rework)"
            return LAAWorkPipelineMetric(
                full: label,
                narrow: label,
                tone: .attention,
                accessibilityValue: "差し戻し \(tally.rework)件"
            )
        }
        let word = LAAWorkReviewerCopy.stateWord(snapshot, loading: loading)
        let tone: LAAWorkPipelineCardTone
        switch word.tone {
        case .link:
            tone = .active
        case .attention:
            tone = .attention
        case .end:
            tone = .error
        case .text, .secondaryText:
            tone = .idle
        }
        return LAAWorkPipelineMetric(
            full: word.text,
            narrow: word.text,
            tone: tone,
            accessibilityValue: word.text
        )
    }

    // MARK: 05 Release / TestFlight

    static func releaseLaneTone(_ state: LAAWorkBuildEnvState) -> LAAWorkPipelineCardTone {
        switch state {
        case .running, .queued: .active
        case .stale, .capped: .attention
        case .unavailable, .unknown: .error
        case .idle: .idle
        }
    }

    /// Checks attention (stale/capped) before active (running/queued) so an active
    /// lane never masks a stale or capped lane.
    static func releaseTone(buildEnvPoll: LAAWorkBuildEnvPollState) -> LAAWorkPipelineCardTone {
        if buildEnvPoll.failure != nil {
            return .error
        }
        guard let snapshot = buildEnvPoll.snapshot else {
            return buildEnvPoll.hasResolved ? .error : .idle
        }
        let states = [snapshot.xcodeCloud.state, snapshot.grokMacVm.state]
        if states.contains(.stale) || states.contains(.capped) {
            return .attention
        }
        if states.contains(.running) || states.contains(.queued) {
            return .active
        }
        if states.allSatisfy({ $0 == .unavailable || $0 == .unknown }) {
            return .error
        }
        return .idle
    }
}

// MARK: - SwiftUI Layout & Orthogonal Open-Arrow Connectors

/// Custom `Layout` backed by `LAAWorkPipelineGeometry` so view identity and poll state
/// never reset across width changes.
struct LAAWorkPipelineLayout: Layout {
    let scale: CGFloat
    let desktop: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? (desktop ? 960 * scale : 358 * scale)
        let geometry = LAAWorkPipelineGeometry(width: width, scale: scale, desktop: desktop)
        return CGSize(width: width, height: geometry.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let geometry = LAAWorkPipelineGeometry(width: bounds.width, scale: scale, desktop: desktop)
        for index in 0..<min(subviews.count, geometry.frames.count) {
            let rect = geometry.frames[index]
            let origin = CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY)
            subviews[index].place(
                at: origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: rect.width, height: rect.height)
            )
        }
    }
}

private struct LAAWorkPipelineArrowShape: Shape {
    let connector: LAAWorkPipelineGeometry.Connector

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let start = connector.start
        let tip = connector.arrowTip
        let w = connector.wingLength
        let s = connector.wingHalfSpread

        path.move(to: start)
        path.addLine(to: tip)

        switch connector.orientation {
        case .horizontal:
            path.move(to: CGPoint(x: tip.x - w, y: tip.y - s))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x - w, y: tip.y + s))
        case .vertical:
            path.move(to: CGPoint(x: tip.x - s, y: tip.y - w))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x + s, y: tip.y - w))
        }
        return path
    }
}

/// Non-interactive architectural background drawing the four straight orthogonal forward
/// connectors as uniform `1.5 * scale` solid teal (`LAAColor.link`) strokes with open arrowheads
/// (`>` horizontal / `v` vertical), matching Usage & Today's `component.roleFlow` grammar.
struct LAAWorkPipelineConnectorsView: View {
    let scale: CGFloat
    let desktop: Bool

    var body: some View {
        GeometryReader { proxy in
            let geometry = LAAWorkPipelineGeometry(width: proxy.size.width, scale: scale, desktop: desktop)
            let lineWidth = LAAWorkPipelineGeometry.connectorLineWidth * scale
            ZStack(alignment: .topLeading) {
                ForEach(Array(geometry.connectors.enumerated()), id: \.offset) { _, connector in
                    LAAWorkPipelineArrowShape(connector: connector)
                        .stroke(
                            LAAColor.link,
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                        )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Straight `1.5pt` (`LAAStroke.icon * scale`) vertical `LAAColor.link` open-arrowhead connector (`v`)
/// separating stacked `r=8` pipeline cards above `.xLarge` Dynamic Type (Iris HF2).
struct LAAWorkPipelineVerticalConnector: View {
    private var scale: CGFloat { LAAType.platformScale }

    var body: some View {
        VerticalArrowShape(scale: scale)
            .stroke(
                LAAColor.link,
                style: StrokeStyle(
                    lineWidth: LAAWorkPipelineGeometry.connectorLineWidth * scale,
                    lineCap: .round,
                    lineJoin: .round
                )
            )
            .frame(width: 14 * scale, height: 16 * scale)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct VerticalArrowShape: Shape {
        let scale: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let midX = rect.midX
            let tipY = rect.maxY - LAAWorkPipelineGeometry.arrowTipInset * scale
            let wingLen = LAAWorkPipelineGeometry.arrowWingLength * scale
            let wingSpread = LAAWorkPipelineGeometry.arrowWingHalfSpread * scale
            path.move(to: CGPoint(x: midX, y: rect.minY))
            path.addLine(to: CGPoint(x: midX, y: tipY))
            path.move(to: CGPoint(x: midX - wingSpread, y: tipY - wingLen))
            path.addLine(to: CGPoint(x: midX, y: tipY))
            path.addLine(to: CGPoint(x: midX + wingSpread, y: tipY - wingLen))
            return path
        }
    }
}

// MARK: - Shared Card Chrome & Static Mark

/// Static 16pt state mark: avoids pulsing 5 dots at once ("one moving lead" rule).
/// Renders in `LAAColor.ownBubbleText` when placed on the single teal focal card.
struct LAAWorkPipelineStateMark: View {
    let tone: LAAWorkPipelineCardTone
    var onFocal: Bool = false

    private var markSize: CGFloat { LAAIconSize.inline * LAAType.platformScale }

    var body: some View {
        Group {
            switch tone {
            case .active:
                Text(verbatim: LAAShape.normal)
                    .laaTextStyle(.note)
                    .foregroundStyle(onFocal ? LAAColor.ownBubbleText : LAAColor.link)
            case .idle:
                Text(verbatim: LAAShape.unknown)
                    .laaTextStyle(.note)
                    .foregroundStyle(onFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.secondaryText)
            case .attention:
                Text(verbatim: LAAShape.attention)
                    .laaTextStyle(.note)
                    .foregroundStyle(onFocal ? LAAColor.ownBubbleText : LAAColor.attention)
            case .error:
                if onFocal {
                    Text(verbatim: LAAShape.attention)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.ownBubbleText)
                } else {
                    LAAWorkStatusMark(status: .error)
                }
            }
        }
        .frame(width: markSize, height: markSize, alignment: .center)
        .accessibilityHidden(true)
    }
}

/// Shared `component.roleFlow` card chrome (`r = 8 * platformScale`):
/// - Focal card (exactly 1 per flow): `LAAColor.ownBubble` solid teal fill with
///   `LAAColor.ownBubbleText` inks and a `1pt` teal outer ring at `2pt` offset when focused/selected.
/// - Non-focal cards: opaque `LAAColor.surface`, `1pt * platformScale` `LAAColor.separator` border,
///   plus an inset `2pt * platformScale` `LAAColor.attention` left spine when `tone == .attention`.
/// Zero glass, zero shadows, zero nested cards.
struct LAAWorkPipelineCardChrome: ViewModifier {
    let tone: LAAWorkPipelineCardTone
    let isFocal: Bool
    let isFocused: Bool

    private var scale: CGFloat { LAAType.platformScale }

    func body(content: Content) -> some View {
        let radius = LAAWorkPipelineGeometry.cardCornerRadius * scale
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill: Color = isFocal ? LAAColor.ownBubble : LAAColor.surface
        let border: Color = isFocal ? LAAColor.ownBubble : LAAColor.separator
        content
            .background(fill, in: shape)
            .overlay(
                shape
                    .strokeBorder(border, lineWidth: LAAStroke.rule * scale)
                    .allowsHitTesting(false)
            )
            .overlay {
                if isFocal && isFocused {
                    RoundedRectangle(cornerRadius: (LAAWorkPipelineGeometry.cardCornerRadius + 2) * scale, style: .continuous)
                        .strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule * scale)
                        .padding(-3 * scale)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .leading) {
                if tone.showsAttentionSpine {
                    Rectangle()
                        .fill(isFocal ? LAAColor.ownBubbleText : LAAColor.attention)
                        .frame(width: LAAStroke.ruleStrong * scale)
                        .padding(.vertical, LAASpace.s12)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
    }
}

extension View {
    func laaWorkPipelineCard(
        tone: LAAWorkPipelineCardTone,
        isFocal: Bool = false,
        isFocused: Bool = false
    ) -> some View {
        modifier(LAAWorkPipelineCardChrome(tone: tone, isFocal: isFocal, isFocused: isFocused))
    }
}

/// Responsive Mac pipeline header row: drops icon first, then shortens title when
/// the window narrows toward minimum width so titles never truncate into 2-character stubs.
struct LAAWorkPipelineDesktopHeader: View {
    let stage: LAAWorkPipelineStage
    let tone: LAAWorkPipelineCardTone
    var isFocal: Bool = false

    private var iconSize: CGFloat { LAAIconSize.inline * LAAType.platformScale }
    private var numeralColor: Color { isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.link }
    private var iconColor: Color { isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.secondaryText }
    private var titleColor: Color { isFocal ? LAAColor.ownBubbleText : LAAColor.text }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                numeralText
                LAAIconImage(stage.icon, size: iconSize)
                    .environment(\.laaIconMono, true)
                    .foregroundStyle(iconColor)
                    .accessibilityHidden(true)
                titleText(stage.desktopTitle, fixed: true)
                Spacer(minLength: LAASpace.s4)
                LAAWorkPipelineStateMark(tone: tone, onFocal: isFocal)
            }
            HStack(alignment: .center, spacing: LAASpace.s8) {
                numeralText
                titleText(stage.desktopTitle, fixed: true)
                Spacer(minLength: LAASpace.s4)
                LAAWorkPipelineStateMark(tone: tone, onFocal: isFocal)
            }
            HStack(alignment: .center, spacing: LAASpace.s4) {
                numeralText
                titleText(stage.shortTitle, fixed: true)
                Spacer(minLength: 0)
                LAAWorkPipelineStateMark(tone: tone, onFocal: isFocal)
            }
            HStack(alignment: .center, spacing: LAASpace.s4) {
                numeralText
                titleText(stage.shortTitle, fixed: false)
                Spacer(minLength: 0)
                LAAWorkPipelineStateMark(tone: tone, onFocal: isFocal)
            }
        }
    }

    private var numeralText: some View {
        Text(verbatim: stage.numeral)
            .laaTextStyle(.note)
            .fontWeight(.semibold)
            .monospacedDigit()
            .foregroundStyle(numeralColor)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func titleText(_ text: String, fixed: Bool) -> some View {
        Text(verbatim: text)
            .laaTextStyle(.secondary)
            .fontWeight(.medium)
            .foregroundStyle(titleColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .fixedSize(horizontal: fixed, vertical: false)
    }
}

/// Standard interior content layout for single-metric pipeline cards (`01` Mac, `02`, `03`, `04`):
/// - iPhone (`desktop == false`): top row numeral + mark, 8pt gap, icon + title, 4pt gap, metric.
/// - Mac (`desktop == true`): responsive header row, 8pt gap, metric.
struct LAAWorkPipelineCardContent: View {
    let stage: LAAWorkPipelineStage
    let metric: LAAWorkPipelineMetric
    let desktop: Bool
    var isFocal: Bool = false

    @Environment(\.dynamicTypeSize) private var typeSize

    private var iconSize: CGFloat { LAAIconSize.inline * LAAType.platformScale }
    private var stacked: Bool { LAAWorkPipelinePresentation.usesFallbackLayout(for: typeSize) }
    private var numeralColor: Color { isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.link }
    private var iconColor: Color { isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.secondaryText }
    private var titleColor: Color { isFocal ? LAAColor.ownBubbleText : LAAColor.text }
    private var metricColor: Color { isFocal ? LAAColor.ownBubbleText : metric.tone.metricColor }

    var body: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    LAAWorkPipelineDesktopHeader(stage: stage, tone: metric.tone, isFocal: isFocal)
                    metricLine
                }
                .padding(LAASpace.s12)
                .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            } else if desktop {
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    LAAWorkPipelineDesktopHeader(stage: stage, tone: metric.tone, isFocal: isFocal)
                    metricLine
                }
                .padding(LAASpace.s12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: LAASpace.s4) {
                        Text(verbatim: stage.numeral)
                            .laaTextStyle(.note)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(numeralColor)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: LAASpace.s4)
                        LAAWorkPipelineStateMark(tone: metric.tone, onFocal: isFocal)
                    }
                    Spacer(minLength: LAASpace.s8)
                    HStack(alignment: .center, spacing: LAASpace.s8) {
                        LAAIconImage(stage.icon, size: iconSize)
                            .environment(\.laaIconMono, true)
                            .foregroundStyle(iconColor)
                            .accessibilityHidden(true)
                        Text(verbatim: stage.compactTitle)
                            .laaTextStyle(.secondary)
                            .fontWeight(.medium)
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer().frame(height: LAASpace.s4)
                    metricLine
                }
                .padding(LAASpace.s12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    private var metricLine: some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: metric.full)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(metricColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text(verbatim: metric.narrow)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(metricColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text(verbatim: metric.full)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(metricColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: - Stage 01: Owner Intake Card & Detail Sheet

struct LAAWorkPipelineIntakeCard: View {
    let desktop: Bool
    var isFocal: Bool = false
    var accessibilityRowMode = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var boardStore = LAADecisionBoardSnapshotStore.shared
    @State private var showingSheet = false
    @State private var pendingURL: URL?

    private var metric: LAAWorkPipelineMetric {
        let snap = boardStore.snapshot
        return LAAWorkPipelinePresentation.intake(
            boardCount: snap.isLoaded ? snap.waitingCount : nil,
            isLoaded: snap.isLoaded
        )
    }

    private var iconSize: CGFloat { LAAIconSize.inline * LAAType.platformScale }

    var body: some View {
        Button {
            showingSheet = true
        } label: {
            Group {
                if accessibilityRowMode {
                    HStack(alignment: .center, spacing: LAASpace.s8) {
                        LAAIconImage(.decision, size: iconSize)
                            .environment(\.laaIconMono, true)
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityHidden(true)
                        Text(verbatim: LAAWorkPipelineStage.intake.desktopTitle)
                            .laaTextStyle(.secondary)
                            .fontWeight(.medium)
                            .foregroundStyle(LAAColor.text)
                        Spacer(minLength: LAASpace.s8)
                        Text(verbatim: metric.full)
                            .laaTextStyle(.note)
                            .fontWeight(.medium)
                            .monospacedDigit()
                            .foregroundStyle(metric.tone.metricColor)
                        LAAWorkPipelineStateMark(tone: metric.tone)
                    }
                    .padding(.vertical, LAASpace.s8)
                    .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                    .contentShape(Rectangle())
                } else if desktop || LAAWorkPipelinePresentation.usesFallbackLayout(for: typeSize) {
                    LAAWorkPipelineCardContent(stage: .intake, metric: metric, desktop: true, isFocal: isFocal)
                        .laaWorkPipelineCard(tone: metric.tone, isFocal: isFocal, isFocused: showingSheet)
                } else {
                    // iPhone Tier 1 (48pt full-width bar): 01 · icon · Owner Intake ─── metric · mark
                    HStack(alignment: .center, spacing: LAASpace.s8) {
                        Text(verbatim: LAAWorkPipelineStage.intake.numeral)
                            .laaTextStyle(.note)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.link)
                            .fixedSize(horizontal: true, vertical: false)
                        LAAIconImage(.decision, size: iconSize)
                            .environment(\.laaIconMono, true)
                            .foregroundStyle(isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.secondaryText)
                            .accessibilityHidden(true)
                        Text(verbatim: LAAWorkPipelineStage.intake.compactTitle)
                            .laaTextStyle(.secondary)
                            .fontWeight(.medium)
                            .foregroundStyle(isFocal ? LAAColor.ownBubbleText : LAAColor.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: LAASpace.s8)
                        Text(verbatim: metric.full)
                            .laaTextStyle(.note)
                            .fontWeight(.medium)
                            .monospacedDigit()
                            .foregroundStyle(isFocal ? LAAColor.ownBubbleText : metric.tone.metricColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        LAAWorkPipelineStateMark(tone: metric.tone, onFocal: isFocal)
                    }
                    .padding(.horizontal, LAASpace.s12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .laaWorkPipelineCard(tone: metric.tone, isFocal: isFocal, isFocused: showingSheet)
                }
            }
        }
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: LAAWorkPipelineStage.intake.desktopTitle))
        .accessibilityValue(Text(verbatim: metric.accessibilityValue))
        .accessibilityHint(Text(verbatim: "確認待ちの判断を表示"))
        .accessibilityIdentifier("work.sessions.pipeline.intake")
        .sheet(isPresented: $showingSheet, onDismiss: {
            if let url = pendingURL {
                pendingURL = nil
                _ = LAAWorkLinkRequest.shared.open(url)
            }
        }) {
            LAAWorkIntakeDetailSheet(
                snapshot: boardStore.snapshot,
                onNavigate: { url in
                    pendingURL = url
                }
            )
            .laaSheetSize(.form)
        }
    }
}

private struct LAAWorkIntakeDetailSheet: View {
    let snapshot: LAADecisionBoardSnapshotStore.Snapshot
    let onNavigate: (URL) -> Void

    @Environment(\.dismiss) private var dismiss

    private var waitingItems: [LAADecision] {
        Array(snapshot.waitingItems.prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: "Owner Intake")
                        .laaTextStyle(.heading)
                        .foregroundStyle(LAAColor.text)
                    if !snapshot.isLoaded {
                        Text(verbatim: "判断ボードの状態を確認中です。")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    } else if snapshot.waitingCount > 0 {
                        Text(verbatim: "社長の確認を待っている判断（\(snapshot.waitingCount)件）")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    } else {
                        Text(verbatim: "確認待ちの判断はありません。")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    if !waitingItems.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(waitingItems.enumerated()), id: \.element.id) { index, decision in
                                if index > 0 {
                                    Rectangle()
                                        .fill(LAAColor.separator)
                                        .frame(height: LAAStroke.rule)
                                        .accessibilityHidden(true)
                                }
                                decisionRow(decision)
                            }
                        }
                    }

                    Button {
                        if let url = URL(string: "laa://work/decisions") {
                            onNavigate(url)
                        }
                        dismiss()
                    } label: {
                        Text(verbatim: "Open Decisions")
                    }
                    .buttonStyle(LAAButtonStyle(.primary))
                    .accessibilityIdentifier("work.sessions.pipeline.intake.openDecisions")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(LAASpace.s24)
        .background(LAAColor.background)
        .accessibilityIdentifier("work.sessions.pipeline.intake.detail")
    }

    private func decisionRow(_ decision: LAADecision) -> some View {
        Button {
            if let url = URL(string: "laa://work/decisions/\(decision.id)") {
                onNavigate(url)
            }
            dismiss()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: LAAShape.attention)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityHidden(true)
                Text(verbatim: decision.title)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: LAASpace.s8)
                LAAIconImage(.externalLink, size: LAAIconSize.inline * LAAType.platformScale)
                    .environment(\.laaIconMono, true)
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, LAASpace.s12)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("work.sessions.pipeline.intake.decision.\(decision.id)")
    }
}
#endif
