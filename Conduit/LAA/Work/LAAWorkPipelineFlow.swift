#if LAA_BUILD
import CoreGraphics
import Foundation
import LAAKit
import SwiftUI

// MARK: - Stage model

/// The five single-purpose stages of Hortensia's Work execution pipeline:
/// `01 Owner Intake`, `02 Quota Router`, `03 Active Swarms`, `04 Veritas Gate`, `05 TestFlight`.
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
        case .intake: "Owner"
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

    /// Nil for Veritas, whose tile shows the staff portrait.
    var icon: LAAIcon? {
        switch self {
        case .intake: .decision
        case .router: .model
        case .swarms: .group
        case .veritas: nil
        case .release: .iphone
        }
    }
}

/// Tone of one stage's metric. The tile's mark carries the same state as a shape.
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
}

// MARK: - Geometry

/// Where the five stages sit and how their lines run.
///
/// - `serpentine` (iPhone): `01 02 03` on the first row, a U-turn on the right, then `04` below
///   `03` and `05` below `02`.
/// - `singleRow` (Mac): one row, when a fifth of the width still fits a stage's words.
enum LAAWorkPipelineGeometry {
    enum Mode: Equatable, Sendable {
        case serpentine
        case singleRow
    }

    static let singleRowMinCell: CGFloat = 96
    /// Words in the right column end before the U-turn beside them.
    static let compactTextWidth: CGFloat = 88
    /// How far right of a tile's centre the U-turn runs.
    private static let turnOffset: CGFloat = LAAFlowMetrics.tile / 2 + LAAFlowMetrics.rowGap

    static func mode(width: CGFloat, scale: CGFloat, desktop: Bool) -> Mode {
        let cell = width / 5
        return desktop && !(cell < singleRowMinCell * scale) ? .singleRow : .serpentine
    }

    static func plan(width rawWidth: CGFloat, scale: CGFloat = 1, desktop: Bool) -> LAAFlowPlan {
        let width = max(0, rawWidth)
        let top = LAAFlowMetrics.tile / 2 * scale
        switch mode(width: width, scale: scale, desktop: desktop) {
        case .singleRow:
            let cell = width / 5
            return LAAFlowPlan(
                width: width,
                height: LAAFlowMetrics.nodeHeight * scale,
                cell: cell,
                centres: (0..<5).map { CGPoint(x: cell * (CGFloat($0) + 0.5), y: top) },
                scale: scale
            ) { tiles, overlap in
                (0..<4).map { straight($0, tiles, overlap) }
            }
        case .serpentine:
            let cell = width / 3
            let pitch = (LAAFlowMetrics.nodeHeight + LAAFlowMetrics.rowGap) * scale
            let columns = (0..<3).map { cell * (CGFloat($0) + 0.5) }
            let turn = min(columns[2] + turnOffset * scale, width - 1)
            return LAAFlowPlan(
                width: width,
                height: pitch + LAAFlowMetrics.nodeHeight * scale,
                cell: cell,
                centres: columns.map { CGPoint(x: $0, y: top) }
                    + [CGPoint(x: columns[2], y: top + pitch), CGPoint(x: columns[1], y: top + pitch)],
                scale: scale
            ) { tiles, overlap in
                let uTurn = LAAFlowPlan.Link(
                    from: 2,
                    to: 3,
                    points: [
                        CGPoint(x: tiles[2].maxX - overlap, y: tiles[2].midY),
                        CGPoint(x: turn, y: tiles[2].midY),
                        CGPoint(x: turn, y: tiles[3].midY),
                        CGPoint(x: tiles[3].maxX - overlap, y: tiles[3].midY),
                    ],
                    step: 2
                )
                return [straight(0, tiles, overlap), straight(1, tiles, overlap), uTurn, straight(3, tiles, overlap)]
            }
        }
    }

    /// The horizontal line from one stage to the next, in whichever direction the row runs.
    private static func straight(_ from: Int, _ tiles: [CGRect], _ overlap: CGFloat) -> LAAFlowPlan.Link {
        let a = tiles[from]
        let b = tiles[from + 1]
        let rightward = a.midX < b.midX
        return LAAFlowPlan.Link(
            from: from,
            to: from + 1,
            points: [
                CGPoint(x: rightward ? a.maxX - overlap : a.minX + overlap, y: a.midY),
                CGPoint(x: rightward ? b.minX + overlap : b.maxX - overlap, y: b.midY),
            ],
            step: from
        )
    }
}

// MARK: - Pipeline presentation helpers

struct LAAWorkPipelineMetric: Equatable, Sendable {
    let full: String
    let narrow: String
    let tone: LAAWorkPipelineCardTone
    let accessibilityValue: String

    static let unread = "—"

    var mark: LAAFlowMark {
        if full == Self.unread { return .unread }
        switch tone {
        case .active: return .active
        case .idle: return .idle
        case .attention: return .attention
        case .error: return .error
        }
    }
}

/// Pure, unit-testable state and metric derivation for all five pipeline stages.
/// Metric text stays strictly English; Japanese descriptions stay in accessibility values and sheets.
enum LAAWorkPipelinePresentation {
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

        // During failover this names the seat in use; the sheet and VoiceOver explain the switch.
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

    /// Dots seats at work for the one-line summary, or nil when a 0 would only mean "not read".
    static func liveDotsCount(in snapshot: LAAWorkDotsSnapshot?) -> Int? {
        guard let snapshot, let active = activeDotsCount(in: snapshot) else { return nil }
        let unread: Set<LAAWorkDotsSeatState> = [.stale, .unavailable, .unknown]
        let hasUnread = LAAWorkDotsSeatID.allCases.contains { unread.contains(snapshot.seat(for: $0).state) }
        return active == 0 && hasUnread ? nil : active
    }

    static func swarms(
        runningSessions: Int,
        dotsPoll: LAAWorkDotsPollState,
        hasLoadedSessions: Bool
    ) -> LAAWorkPipelineMetric {
        let count = max(0, runningSessions)
        let dotsSnapshot = dotsPoll.snapshot
        // Same stale-seat rule as the one-line summary: 0 active with an unread seat is "—", not 0/2.
        let activeDots = liveDotsCount(in: dotsSnapshot)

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
    /// Omits `▲` from text because the tile's mark already carries the shape.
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

    static func release(buildEnvPoll: LAAWorkBuildEnvPollState) -> LAAWorkPipelineMetric {
        let tone = releaseTone(buildEnvPoll: buildEnvPoll)
        let states = buildEnvPoll.snapshot.map { [$0.xcodeCloud.state, $0.grokMacVm.state] } ?? []
        let word: String
        switch tone {
        case .attention: word = states.contains(.stale) ? "Stale" : "Capped"
        case .active: word = "Building"
        case .error: word = LAAWorkPipelineMetric.unread
        case .idle: word = states.isEmpty ? LAAWorkPipelineMetric.unread : "Idle"
        }
        let lanes = LAAWorkBuildEnvLaneID.allCases.map { lane -> String in
            let display = LAAWorkBuildEnvPresentation.display(laneID: lane, poll: buildEnvPoll)
            return "\(display.laneName)、\(display.accessibilityValue)"
        }
        return LAAWorkPipelineMetric(
            full: word,
            narrow: word,
            tone: tone,
            accessibilityValue: lanes.joined(separator: "。")
        )
    }
}

// MARK: - Swarm summary

/// Everything working right now, as one line under the graph. A source that was not read is nil
/// and shows `—`, never 0.
struct LAAWorkSwarmSummary: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        let label: String
        let count: Int?
        var text: String { "\(label) \(count.map(String.init) ?? LAAWorkPipelineMetric.unread)" }
        var isRunning: Bool { (count ?? 0) > 0 }
    }

    let parts: [Part]

    init(sessions: [LAAWorkSession], sessionsLoaded: Bool, dots: Int?, compute: LAAReviewerSnapshot.Compute?) {
        let running = Self.running(sessions)
        let ds1214 = running.filter(Self.isDS1214).count
        let live = LAAWorkLiveCompute(compute: compute)
        parts = [
            Part(label: "Sessions", count: sessionsLoaded ? running.count - ds1214 : nil),
            Part(label: "Dots", count: dots),
            Part(label: "WebGemini", count: live.web.runningCount),
            Part(label: "DS1214", count: sessionsLoaded ? ds1214 : nil),
            Part(label: "Colab", count: live.colab.vmCount),
        ]
    }

    /// For narrow lines: resting sources give way, except WebGemini.
    var compactParts: [Part] { parts.filter { $0.count != 0 || $0.label == "WebGemini" } }

    /// The sessions behind the stage 03 count (`LAAWorkSessionTally.running`).
    static func running(_ sessions: [LAAWorkSession]) -> [LAAWorkSession] {
        sessions.filter { !$0.isArchived && !$0.needsDecision && ["running", "created"].contains($0.phase) }
    }

    /// DS1214 is DeepSeek V4.1 Flash. Its id differs by route (`deepseek-v4p1-flash-1214-ultrafast`,
    /// `DeepSeek-V4.1-Flash-1214`), and OpenGateway serves nothing else.
    static func isDS1214(_ session: LAAWorkSession) -> Bool {
        guard let used = session.observed ?? session.requested else { return false }
        if used.provider?.lowercased() == "pi-opengateway" { return true }
        let model = (used.model ?? "").lowercased()
            .replacingOccurrences(of: "v4p1", with: "v4.1")
            .replacingOccurrences(of: "v4-1", with: "v4.1")
        return model.contains("deepseek-v4.1-flash")
    }
}

struct LAAWorkSwarmLine: View {
    let summary: LAAWorkSwarmSummary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if LAAFlowMetrics.stacks(typeSize) {
                line(summary.parts).fixedSize(horizontal: false, vertical: true)
            } else {
                ViewThatFits(in: .horizontal) {
                    line(summary.parts).fixedSize()
                    line(summary.compactParts).fixedSize()
                    line(summary.compactParts).truncationMode(.tail)
                }
                .lineLimit(1)
            }
        }
        .laaTextStyle(.note)
        .monospacedDigit()
        .foregroundStyle(LAAColor.secondaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: summary.parts
            .map { "\($0.label) \($0.count.map(String.init) ?? "未確認")" }
            .joined(separator: "、")))
        .accessibilityIdentifier("work.sessions.pipeline.summary")
    }

    private func line(_ parts: [LAAWorkSwarmSummary.Part]) -> Text {
        var text = AttributedString()
        for (index, part) in parts.enumerated() {
            if index > 0 { text += AttributedString(" · ") }
            var run = AttributedString(part.text)
            if part.isRunning { run.swiftUI.foregroundColor = LAAColor.link }
            text += run
        }
        return Text(text)
    }
}

// MARK: - Graph

/// The five stages as a graph, or as a joined list at large text sizes. Each stage view is one
/// button whose label is `LAAWorkPipelineNode`.
struct LAAWorkPipelineGraph<Intake: View, Router: View, Swarms: View, Veritas: View, Release: View>: View {
    let desktop: Bool
    @ViewBuilder let intake: () -> Intake
    @ViewBuilder let router: () -> Router
    @ViewBuilder let swarms: () -> Swarms
    @ViewBuilder let veritas: () -> Veritas
    @ViewBuilder let release: () -> Release

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if LAAFlowMetrics.stacks(typeSize) {
            VStack(alignment: .leading, spacing: 0) {
                intake()
                LAAFlowStackConnector(step: 0).zIndex(-1)
                router()
                LAAFlowStackConnector(step: 1).zIndex(-1)
                swarms()
                LAAFlowStackConnector(step: 2).zIndex(-1)
                veritas()
                LAAFlowStackConnector(step: 3).zIndex(-1)
                release()
            }
        } else {
            let scale = LAAType.platformScale
            let desktop = desktop
            LAAFlowGraph(
                idealWidth: (desktop ? 960 : 358) * scale,
                plan: { LAAWorkPipelineGeometry.plan(width: $0, scale: scale, desktop: desktop) }
            ) {
                intake()
                router()
                swarms()
                veritas()
                release()
            }
        }
    }
}

/// One stage's tile and words.
struct LAAWorkPipelineNode: View {
    let stage: LAAWorkPipelineStage
    let metric: LAAWorkPipelineMetric
    let isFocal: Bool
    let isSelected: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.laaDesktop) private var desktop

    var body: some View {
        let scale = LAAType.platformScale
        let stacked = LAAFlowMetrics.stacks(typeSize)
        LAAFlowNode(
            number: stage.numeral,
            mark: metric.mark,
            title: desktop || stacked ? stage.desktopTitle : stage.compactTitle,
            shortTitle: stage.compactTitle,
            detail: metric.full,
            shortDetail: metric.narrow,
            detailColor: metric.tone.metricColor,
            isFocal: isFocal,
            artwork: stage.icon == nil ? .portrait : .icon,
            isSelected: isSelected,
            stack: stacked ? .init(joinsAbove: stage != .intake, joinsBelow: stage != .release) : nil,
            textWidth: desktop ? nil : LAAWorkPipelineGeometry.compactTextWidth
        ) {
            if let icon = stage.icon {
                LAAIconImage(icon, size: LAAFlowMetrics.iconSize * scale)
                    .environment(\.laaIconMono, true)
            } else {
                LAAStaffStill(staff: .reviewer, size: LAAFlowMetrics.portraitSize * scale)
            }
        }
    }
}

// MARK: - Stage 01: Owner Intake

struct LAAWorkPipelineIntakeCard: View {
    let isFocal: Bool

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

    var body: some View {
        Button {
            showingSheet = true
        } label: {
            LAAWorkPipelineNode(stage: .intake, metric: metric, isFocal: isFocal, isSelected: showingSheet)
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
