#if LAA_BUILD
import LAAKit
import SwiftUI

/// Conditional ETag / 304 polling outcome for `GET /v1/sessions/reviewer`.
enum LAAWorkReviewerPoll: Equatable {
    case updated(LAAReviewerSnapshot, etag: String?)
    case notModified(etag: String?)
    case cancelled
    case failed

    @MainActor static func fetch(_ bridge: LAABridgeSession, ifNoneMatch: String?) async -> Self {
        do {
            let result: LAABridgeResponse<LAAReviewerSnapshot> = try await bridge.request(
                method: "GET",
                path: "/v1/sessions/reviewer",
                ifNoneMatch: ifNoneMatch
            )
            return .updated(result.data, etag: result.etag)
        } catch is CancellationError {
            return .cancelled
        } catch let error as LAABridgeHTTPError where error.status == 304 {
            return .notModified(etag: error.currentETag ?? ifNoneMatch)
        } catch {
            return .failed
        }
    }
}

/// Keeps the last reviewer snapshot and its weak ETag scoped to the paired
/// Bridge device so steady-state 304 responses emit zero SwiftUI state writes.
struct LAAWorkReviewerPollState: Equatable {
    var snapshot: LAAReviewerSnapshot?
    var etag: String?
    var deviceID: String?

    var requestETag: String? {
        snapshot == nil ? nil : etag
    }

    mutating func syncPairing(paired: Bool, deviceID: String?) {
        guard paired else {
            snapshot = nil
            etag = nil
            self.deviceID = nil
            return
        }
        if self.deviceID != deviceID {
            snapshot = nil
            etag = nil
            self.deviceID = deviceID
        }
    }

    mutating func apply(_ outcome: LAAWorkReviewerPoll) {
        switch outcome {
        case .updated(let next, let nextETag):
            if snapshot != next { snapshot = next }
            if etag != nextETag { etag = nextETag }
        case .notModified(let nextETag):
            if let nextETag, etag != nextETag { etag = nextETag }
        case .cancelled:
            break
        case .failed:
            snapshot = nil
            etag = nil
        }
    }
}

/// Review changes independently of the Sessions list's conditional GET.
struct LAAWorkReviewer: View {
    struct PipelineConfig {
        let isVisible: Bool
        var refreshToken: Int = 0
        var onOpenSwarmSession: ((String) -> Void)? = nil
        #if DEBUG
        var previewReviewerSnapshot: LAAReviewerSnapshot? = nil
        var previewDotsSnapshot: LAAWorkDotsSnapshot? = nil
        var previewBuildEnvSnapshot: LAAWorkBuildEnvSnapshot? = nil
        #endif
    }

    let tally: LAAWorkReviewerTally
    var sessions: [LAAWorkSession] = []
    var hasLoadedSessions = true
    var onOpenSession: ((String) -> Void)? = nil
    var compact = false
    var inline = false
    var pipeline: PipelineConfig? = nil
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaWindowOnScreen) private var onScreen
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var decisionBoardStore = LAADecisionBoardSnapshotStore.shared
    @State private var poll = LAAWorkReviewerPollState()
    @State private var loading = true
    @State private var showingActivity = false
    @State private var pendingOpenSessionID: String?
    @State private var activeDotsCount = 0

    #if DEBUG
    private var fixture: LAAWorkReviewerFixture.Launch? { LAAWorkReviewerFixture.launched }
    #endif

    private var hasFixture: Bool {
        #if DEBUG
        return fixture != nil || pipeline?.previewReviewerSnapshot != nil
        #else
        return false
        #endif
    }

    private var snapshot: LAAReviewerSnapshot? {
        #if DEBUG
        return pipeline?.previewReviewerSnapshot ?? fixture?.snapshot ?? poll.snapshot
        #else
        return poll.snapshot
        #endif
    }

    private var displaySessions: [LAAWorkSession] {
        #if DEBUG
        return fixture?.sessions ?? sessions
        #else
        return sessions
        #endif
    }

    private var displayTally: LAAWorkReviewerTally {
        #if DEBUG
        return fixture.map { LAAWorkReviewerTally(sessions: $0.sessions) } ?? tally
        #else
        return tally
        #endif
    }

    private var listLoaded: Bool {
        #if DEBUG
        return (fixture != nil || pipeline?.previewReviewerSnapshot != nil) ? true : hasLoadedSessions
        #else
        return hasLoadedSessions
        #endif
    }

    private var isLoading: Bool {
        #if DEBUG
        return (fixture != nil || pipeline?.previewReviewerSnapshot != nil) ? false : loading
        #else
        return loading
        #endif
    }

    nonisolated static func shouldPoll(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool,
        behindSettingsCard: Bool
    ) -> Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive,
            covered: behindSettingsCard
        )
    }

    private var visible: Bool {
        bridge.status == .paired && (desktop || tabActive) && Self.shouldPoll(
            scenePhase: phase, isOnScreen: onScreen, desktop: desktop,
            tabActive: desktop || tabActive, behindSettingsCard: behindSettingsCard)
    }

    /// Compact reviewer pill keeps the HIG minimum row/tap height (`>= 44pt` on iPhone).
    static func minimumTapHeight(compact: Bool) -> CGFloat {
        LAASpacing.minimumRowHeight
    }

    private var badgeState: LAAStaffMotionState {
        snapshot?.state == "running" ? .thinking : .idle
    }

    private var line2: LAAWorkReviewerCopy.HeaderLine2 {
        LAAWorkReviewerCopy.headerLine2(snapshot: snapshot, sessions: displaySessions, tally: displayTally)
    }

    private var stateWord: (text: String, tone: LAAWorkTone) {
        LAAWorkReviewerCopy.stateWord(snapshot, loading: isLoading)
    }

    private var accessibilityValue: String {
        LAAWorkReviewerCopy.headerAccessibilityValue(
            snapshot: snapshot, sessions: displaySessions, tally: displayTally, loading: isLoading)
    }

    private var reviewerButton: some View {
        let word = stateWord
        let second = line2
        return Button { showingActivity = true } label: {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                LAAStaffThinkingBadge(profile: "laa-reviewer", state: badgeState, size: 20)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: LAAStaff.reviewer.name)
                            .laaTextStyle(.secondary).fontWeight(.medium).foregroundStyle(LAAColor.text)
                        Text(verbatim: word.text)
                            .laaTextStyle(.note).fontWeight(.medium).foregroundStyle(word.tone.color)
                            .monospacedDigit()
                        Text(verbatim: second.full)
                            .laaTextStyle(.note).foregroundStyle(second.tone.color)
                            .monospacedDigit()
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                                Text(verbatim: LAAStaff.reviewer.name)
                                    .laaTextStyle(.secondary).fontWeight(.medium)
                                    .foregroundStyle(LAAColor.text)
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: LAASpace.s4)
                                Text(verbatim: word.text)
                                    .laaTextStyle(.note).fontWeight(.medium)
                                    .foregroundStyle(word.tone.color)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            Text(verbatim: word.text)
                                .laaTextStyle(.note).fontWeight(.medium)
                                .foregroundStyle(word.tone.color)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: second.full)
                                .laaTextStyle(.note).foregroundStyle(second.tone.color)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(verbatim: second.narrow)
                                .laaTextStyle(.note).foregroundStyle(second.tone.color)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(verbatim: second.full)
                                .laaTextStyle(.note).foregroundStyle(second.tone.color)
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.minimumTapHeight(compact: compact), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: "Veritas"))
        .accessibilityValue(Text(verbatim: accessibilityValue))
        .accessibilityHint(Text(verbatim: "検収の詳細を表示"))
        .accessibilityIdentifier("work.sessions.reviewer")
    }

    private var pipelineVeritasMetric: LAAWorkPipelineMetric {
        LAAWorkPipelinePresentation.veritas(snapshot: snapshot, tally: displayTally, loading: isLoading)
    }

    private func pipelineReviewerButton(isFocal: Bool) -> some View {
        let metric = pipelineVeritasMetric
        return Button { showingActivity = true } label: {
            LAAWorkPipelineCardContent(stage: .veritas, metric: metric, desktop: desktop, isFocal: isFocal)
                .laaWorkPipelineCard(tone: metric.tone, isFocal: isFocal, isFocused: showingActivity)
        }
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: "Veritas"))
        .accessibilityValue(Text(verbatim: accessibilityValue))
        .accessibilityHint(Text(verbatim: "検収の詳細を表示"))
        .accessibilityIdentifier("work.sessions.reviewer")
    }

    private var computeCell: some View {
        LAAWorkComputeCell(compute: snapshot?.compute, sessions: displaySessions, listLoaded: listLoaded)
    }

    @ViewBuilder
    private func makeDotsStrip(
        config: PipelineConfig,
        showTopRule: Bool,
        pipelineCard: Bool,
        pipelineFocal: Bool,
        runningSessions: [LAAWorkSession],
        runningCount: Int
    ) -> some View {
        #if DEBUG
        LAAWorkDotsStrip(
            isVisible: config.isVisible,
            refreshToken: config.refreshToken,
            showTopRule: showTopRule,
            pipelineCard: pipelineCard,
            pipelineFocal: pipelineFocal,
            runningSessions: runningSessions,
            runningCountOverride: runningCount,
            hasLoadedSessions: listLoaded,
            onActiveDotsCountChange: { activeDotsCount = $0 },
            onOpenSession: config.onOpenSwarmSession,
            previewSnapshot: config.previewDotsSnapshot
        )
        #else
        LAAWorkDotsStrip(
            isVisible: config.isVisible,
            refreshToken: config.refreshToken,
            showTopRule: showTopRule,
            pipelineCard: pipelineCard,
            pipelineFocal: pipelineFocal,
            runningSessions: runningSessions,
            runningCountOverride: runningCount,
            hasLoadedSessions: listLoaded,
            onActiveDotsCountChange: { activeDotsCount = $0 },
            onOpenSession: config.onOpenSwarmSession
        )
        #endif
    }

    @ViewBuilder
    private func makeBuildEnvStrip(
        config: PipelineConfig,
        showTopRule: Bool,
        pipelineCard: Bool,
        pipelineFocal: Bool
    ) -> some View {
        #if DEBUG
        LAAWorkBuildEnvStrip(
            isVisible: config.isVisible,
            refreshToken: config.refreshToken,
            showTopRule: showTopRule,
            pipelineCard: pipelineCard,
            pipelineFocal: pipelineFocal,
            previewSnapshot: config.previewBuildEnvSnapshot
        )
        #else
        LAAWorkBuildEnvStrip(
            isVisible: config.isVisible,
            refreshToken: config.refreshToken,
            showTopRule: showTopRule,
            pipelineCard: pipelineCard,
            pipelineFocal: pipelineFocal
        )
        #endif
    }

    private func pipelineView(_ config: PipelineConfig) -> some View {
        let runningSessions = displaySessions.filter { !$0.isArchived && ["running", "created"].contains($0.phase) }
        let runningCount = LAAWorkSessionTally(sessions: displaySessions).running
        let boardSnap = decisionBoardStore.snapshot
        let focal = LAAWorkPipelinePresentation.focalStage(
            runningSessions: runningCount,
            activeDotsCount: activeDotsCount,
            veritasTally: displayTally,
            veritasSnapshot: snapshot,
            waitingOwnerDecisions: boardSnap.waitingCount,
            boardLoaded: boardSnap.isLoaded
        )
        return Group {
            if LAAWorkPipelinePresentation.usesFallbackLayout(for: typeSize) {
                // Iris HF2: Above `.xLarge`, preserve the shared `r=8` 5-card flow vertically in strict
                // causal order (`01` -> `02` -> `03` -> `04` -> `05`) with `1.5pt` teal open-arrowhead
                // connectors and the single active teal focal stage.
                VStack(alignment: .leading, spacing: 0) {
                    LAAWorkPipelineIntakeCard(
                        desktop: desktop,
                        isFocal: focal == .intake
                    )
                    LAAWorkPipelineVerticalConnector()
                        .padding(.leading, LAASpace.s12)
                    LAAWorkComputeCell(
                        compute: snapshot?.compute,
                        sessions: displaySessions,
                        listLoaded: listLoaded,
                        pipelineCard: true,
                        pipelineFocal: focal == .router
                    )
                    LAAWorkPipelineVerticalConnector()
                        .padding(.leading, LAASpace.s12)
                    makeDotsStrip(
                        config: config,
                        showTopRule: false,
                        pipelineCard: true,
                        pipelineFocal: focal == .swarms,
                        runningSessions: runningSessions,
                        runningCount: runningCount
                    )
                    LAAWorkPipelineVerticalConnector()
                        .padding(.leading, LAASpace.s12)
                    pipelineReviewerButton(isFocal: focal == .veritas)
                    LAAWorkPipelineVerticalConnector()
                        .padding(.leading, LAASpace.s12)
                    makeBuildEnvStrip(
                        config: config,
                        showTopRule: false,
                        pipelineCard: true,
                        pipelineFocal: focal == .release
                    )
                }
            } else {
                LAAWorkPipelineLayout(scale: LAAType.platformScale, desktop: desktop) {
                    LAAWorkPipelineIntakeCard(
                        desktop: desktop,
                        isFocal: focal == .intake
                    )
                    LAAWorkComputeCell(
                        compute: snapshot?.compute,
                        sessions: displaySessions,
                        listLoaded: listLoaded,
                        pipelineCard: true,
                        pipelineFocal: focal == .router
                    )
                    makeDotsStrip(
                        config: config,
                        showTopRule: false,
                        pipelineCard: true,
                        pipelineFocal: focal == .swarms,
                        runningSessions: runningSessions,
                        runningCount: runningCount
                    )
                    pipelineReviewerButton(isFocal: focal == .veritas)
                    makeBuildEnvStrip(
                        config: config,
                        showTopRule: false,
                        pipelineCard: true,
                        pipelineFocal: focal == .release
                    )
                }
                .background(
                    LAAWorkPipelineConnectorsView(
                        scale: LAAType.platformScale,
                        desktop: desktop
                    )
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.sessions.pipeline")
    }

    var body: some View {
        Group {
            if let pipeline {
                pipelineView(pipeline)
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    reviewerButton
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(height: LAAStroke.rule)
                        .accessibilityHidden(true)
                    computeCell
                }
            } else {
                HStack(alignment: .center, spacing: LAASpace.s8) {
                    reviewerButton
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: 28)
                        .accessibilityHidden(true)
                    computeCell
                }
            }
        }
        .frame(minWidth: inline ? 340 : nil)
        .sheet(isPresented: $showingActivity, onDismiss: {
            if let id = pendingOpenSessionID {
                pendingOpenSessionID = nil
                onOpenSession?(id)
            }
        }) {
            LAAReviewerActivity(
                snapshot: snapshot,
                tally: displayTally,
                sessions: displaySessions,
                listLoaded: listLoaded,
                onOpenSession: onOpenSession == nil ? nil : { id in pendingOpenSessionID = id }
            )
            .laaSheetSize(.form)
        }
        .task(id: "\(bridge.revision)-\(visible)") {
            if hasFixture {
                if loading { loading = false }
                return
            }
            let paired = bridge.status == .paired
            var synced = poll
            synced.syncPairing(paired: paired, deviceID: bridge.deviceID)
            if synced != poll { poll = synced }
            guard paired else {
                if loading { loading = false }
                return
            }
            guard visible else { return }
            let wantsLoading = poll.snapshot == nil
            if loading != wantsLoading { loading = wantsLoading }
            while !Task.isCancelled {
                let outcome = await LAAWorkReviewerPoll.fetch(bridge, ifNoneMatch: poll.requestETag)
                guard !Task.isCancelled else { return }
                var next = poll
                next.apply(outcome)
                if next != poll { poll = next }
                if loading { loading = false }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }
}

private struct LAAReviewerActivity: View {
    let snapshot: LAAReviewerSnapshot?
    let tally: LAAWorkReviewerTally
    let sessions: [LAAWorkSession]
    let listLoaded: Bool
    let onOpenSession: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss

    private var badgeState: LAAStaffMotionState {
        snapshot?.state == "running" ? .thinking : .idle
    }

    var body: some View {
        let now = Date()
        let word = LAAWorkReviewerCopy.stateWord(snapshot)
        let hero = LAAWorkReviewerCopy.hero(snapshot, sessions: sessions, now: now)
        let rows = LAAWorkReviewerCopy.reviewRows(sessions, now: now)
        let history = LAAWorkReviewerCopy.historyRows(snapshot?.events ?? [], now: now)
        return VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(alignment: .top, spacing: LAASpace.s12) {
                LAAStaffThinkingBadge(profile: "laa-reviewer", state: badgeState, size: LAASpace.s48)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: LAAStaff.reviewer.name)
                            .laaTextStyle(.heading).foregroundStyle(LAAColor.text)
                        Text(verbatim: word.text)
                            .laaTextStyle(.secondary).fontWeight(.medium)
                            .foregroundStyle(word.tone.color)
                            .monospacedDigit()
                    }
                    Text(verbatim: hero.sentence)
                        .laaTextStyle(.body).foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let second = hero.second {
                        Text(verbatim: second)
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                }
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s24) {
                    LAAWorkReviewerActivityStrip(tally: tally, listLoaded: listLoaded)
                    reviewSection(rows)
                    if !history.isEmpty { historySection(history) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(LAASpace.s24)
        .background(LAAColor.background)
        .accessibilityIdentifier("work.sessions.reviewer.detail")
    }

    @ViewBuilder private func reviewSection(_ rows: [LAAWorkReviewerCopy.ReviewRow]) -> some View {
        if rows.isEmpty {
            Text(verbatim: "検収の記録がまだありません。")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(LAAColor.separator)
                            .frame(height: LAAStroke.rule)
                            .accessibilityHidden(true)
                    }
                    reviewRow(row)
                }
            }
        }
    }

    private func reviewRow(_ row: LAAWorkReviewerCopy.ReviewRow) -> some View {
        let content = VStack(alignment: .leading, spacing: LAASpace.s4) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                if let ref = row.ref {
                    Text(verbatim: ref)
                        .laaTextStyle(.note).monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(verbatim: row.title)
                    .laaTextStyle(.body).foregroundStyle(LAAColor.text)
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                if row.verdict.attention {
                    Text(LAAShape.attention)
                        .laaTextStyle(.note)
                        .foregroundStyle(row.verdict.tone.color)
                        .accessibilityHidden(true)
                }
                Text(verbatim: row.verdict.label)
                    .laaTextStyle(.note).fontWeight(.semibold)
                    .foregroundStyle(row.verdict.tone.color)
                    .fixedSize(horizontal: true, vertical: false)
                ForEach(Array(row.counts.enumerated()), id: \.offset) { _, count in
                    Text(verbatim: "·")
                        .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                    Text(verbatim: count)
                        .laaTextStyle(.note).monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: LAASpace.s8)
                if let time = row.time {
                    Text(verbatim: time)
                        .laaTextStyle(.note).monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            if let note = row.note {
                Text(verbatim: note)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, LAASpace.s12)
        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
        .contentShape(Rectangle())

        return Group {
            if let onOpenSession {
                Button {
                    dismiss()
                    onOpenSession(row.sessionID)
                } label: {
                    content
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("work.sessions.reviewer.openSession.\(row.sessionID)")
            } else {
                content
            }
        }
    }

    private func historySection(_ rows: [LAAWorkReviewerCopy.HistoryRow]) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Text(verbatim: "History")
                .laaTextStyle(.section).foregroundStyle(LAAColor.text)
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                        Text(verbatim: row.time ?? "")
                            .laaTextStyle(.note).monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                            .frame(minWidth: 84 * LAAType.platformScale, alignment: .leading)
                        if row.isError {
                            LAAWorkStatusMark(status: .error).accessibilityHidden(true)
                        }
                        Text(verbatim: row.text)
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
#endif
