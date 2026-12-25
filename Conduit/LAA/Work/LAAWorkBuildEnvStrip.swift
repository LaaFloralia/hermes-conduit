#if LAA_BUILD
import LAAKit
import SwiftUI

/// Compact, always-visible single-row build environment status strip placed
/// directly beneath the 1-row Dots1/Dots2 strip in both iPhone and Mac Sessions
/// headers (`Xcode Cloud` and `Grok VM` side-by-side).
///
/// Polls `GET /v1/sessions/build-env` independently using a weak ETag so
/// steady-state polls return 304 with zero SwiftUI writes and never interfere
/// with Sessions list loading or Dots status.
struct LAAWorkBuildEnvStrip: View {
    let isVisible: Bool
    var refreshToken: Int = 0
    var showTopRule: Bool = true
    var pipelineCard: Bool = false
    var pipelineFocal: Bool = false
    #if DEBUG
    var previewSnapshot: LAAWorkBuildEnvSnapshot? = nil
    #endif

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var poll = LAAWorkBuildEnvPollState()
    @State private var selectedLane: LAAWorkBuildEnvLaneID?

    private var activeFixture: LAAWorkBuildEnvSnapshot? {
        #if DEBUG
        return previewSnapshot ?? LAAWorkBuildEnvFixture.launched
        #else
        return nil
        #endif
    }

    private var effectivePoll: LAAWorkBuildEnvPollState {
        if let fixture = activeFixture {
            var state = LAAWorkBuildEnvPollState()
            state.apply(.updated(fixture, etag: nil))
            return state
        }
        return poll
    }

    private var shouldPoll: Bool {
        LAAWorkBuildEnvPresentation.shouldPoll(
            paired: bridge.status == .paired,
            isVisible: isVisible,
            hasFixture: activeFixture != nil
        )
    }

    var body: some View {
        let current = effectivePoll
        let xcc = LAAWorkBuildEnvPresentation.display(laneID: .xcodeCloud, poll: current)
        let grok = LAAWorkBuildEnvPresentation.display(laneID: .grokMacVm, poll: current)
        let cardTone = LAAWorkPipelinePresentation.releaseTone(buildEnvPoll: current)

        Group {
            if pipelineCard {
                pipelineCardView(poll: current, xcc: xcc, grok: grok, cardTone: cardTone)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if showTopRule {
                        Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                    }
                    HStack(alignment: .center, spacing: 0) {
                        laneCell(xcc)
                            .padding(.trailing, LAASpace.s8)
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(width: LAAStroke.rule, height: 28)
                            .accessibilityHidden(true)
                        laneCell(grok)
                            .padding(.leading, LAASpace.s8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.sessions.buildEnv")
        .sheet(item: $selectedLane) { laneID in
            LAAWorkBuildEnvDetailSheet(selectedLaneID: laneID, poll: effectivePoll)
                .laaSheetSize(.form)
        }
        .task(id: "\(bridge.revision)-\(bridge.status == .paired)-\(refreshToken)-\(shouldPoll)") {
            guard activeFixture == nil else { return }
            var synced = poll
            synced.syncPairing(status: bridge.status, deviceID: bridge.deviceID)
            if synced != poll { poll = synced }
            guard shouldPoll else { return }
            let requestedDeviceID = bridge.deviceID
            while !Task.isCancelled {
                let outcome = await LAAWorkBuildEnvPoll.fetch(bridge, ifNoneMatch: poll.requestETag)
                guard !Task.isCancelled else { return }
                guard bridge.deviceID == requestedDeviceID else { return }
                var next = poll
                next.apply(outcome)
                if next != poll { poll = next }
                guard let delay = LAAWorkBuildEnvPoll.nextDelaySeconds(after: next.failure) else { return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    private func pipelineCardView(
        poll: LAAWorkBuildEnvPollState,
        xcc: LAAWorkBuildEnvLaneDisplay,
        grok: LAAWorkBuildEnvLaneDisplay,
        cardTone: LAAWorkPipelineCardTone
    ) -> some View {
        let iconSize = LAAIconSize.inline * LAAType.platformScale
        let xccTone = pipelineLaneTone(laneID: .xcodeCloud, poll: poll, fallback: xcc.mark)
        let grokTone = pipelineLaneTone(laneID: .grokMacVm, poll: poll, fallback: grok.mark)
        return Group {
            if LAAWorkPipelinePresentation.usesFallbackLayout(for: typeSize) {
                // Vertical large-text card (Iris HF2): full `05 TestFlight` header over the two lane buttons
                // using intrinsic height so the card never expands or clips inside the vertical stack.
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Button {
                        selectedLane = .xcodeCloud
                    } label: {
                        LAAWorkPipelineDesktopHeader(stage: .release, tone: cardTone, isFocal: pipelineFocal)
                            .padding(.horizontal, LAASpace.s12)
                            .padding(.top, LAASpace.s12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: LAAWorkPipelineStage.release.desktopTitle))
                    .accessibilityHint(Text(verbatim: "ビルド環境の詳細を表示"))
                    .accessibilityIdentifier("work.sessions.pipeline.release")

                    pipelineLanesPair(
                        xcc: xcc, xccTone: xccTone,
                        grok: grok, grokTone: grokTone,
                        desktopBand: false
                    )
                    .padding(.horizontal, LAASpace.s4)
                    .padding(.bottom, LAASpace.s4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if desktop {
                // Top band: stage header; bottom band: 28pt-scaled lanes with 4pt bottom inset
                // so lane minY (40*scale) stays below Card 03's Dots midY (36*scale).
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        selectedLane = .xcodeCloud
                    } label: {
                        LAAWorkPipelineDesktopHeader(stage: .release, tone: cardTone, isFocal: pipelineFocal)
                            .padding(.horizontal, LAASpace.s12)
                            .padding(.top, LAASpace.s12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: LAAWorkPipelineStage.release.desktopTitle))
                    .accessibilityHint(Text(verbatim: "ビルド環境の詳細を表示"))
                    .accessibilityIdentifier("work.sessions.pipeline.release")

                    pipelineLanesPair(
                        xcc: xcc, xccTone: xccTone,
                        grok: grok, grokTone: grokTone,
                        desktopBand: true
                    )
                    .padding(.horizontal, LAASpace.s8)
                    .padding(.bottom, LAASpace.s4 * LAAType.platformScale)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                // iPhone Tier 3 (48pt full-width bar): 05 Release | Xcode Cloud | Grok VM
                HStack(alignment: .center, spacing: 0) {
                    Button {
                        selectedLane = .xcodeCloud
                    } label: {
                        HStack(alignment: .center, spacing: LAASpace.s4) {
                            Text(verbatim: LAAWorkPipelineStage.release.numeral)
                                .laaTextStyle(.note)
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .foregroundStyle(pipelineFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.link)
                                .fixedSize(horizontal: true, vertical: false)
                            LAAIconImage(.iphone, size: iconSize)
                                .environment(\.laaIconMono, true)
                                .foregroundStyle(pipelineFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.secondaryText)
                                .accessibilityHidden(true)
                            Text(verbatim: LAAWorkPipelineStage.release.compactTitle)
                                .laaTextStyle(.secondary)
                                .fontWeight(.medium)
                                .foregroundStyle(pipelineFocal ? LAAColor.ownBubbleText : LAAColor.text)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.leading, LAASpace.s12)
                        .padding(.trailing, LAASpace.s8)
                        .frame(minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: LAAWorkPipelineStage.release.compactTitle))
                    .accessibilityHint(Text(verbatim: "ビルド環境の詳細を表示"))
                    .accessibilityIdentifier("work.sessions.pipeline.release")

                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s24)
                        .accessibilityHidden(true)

                    pipelineLanesPair(
                        xcc: xcc, xccTone: xccTone,
                        grok: grok, grokTone: grokTone,
                        desktopBand: false
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .laaWorkPipelineCard(tone: cardTone, isFocal: pipelineFocal, isFocused: selectedLane != nil)
    }

    private func pipelineLaneTone(
        laneID: LAAWorkBuildEnvLaneID,
        poll: LAAWorkBuildEnvPollState,
        fallback: LAAWorkStatus
    ) -> LAAWorkPipelineCardTone {
        if let snapshot = poll.snapshot {
            let state = laneID == .xcodeCloud ? snapshot.xcodeCloud.state : snapshot.grokMacVm.state
            return LAAWorkPipelinePresentation.releaseLaneTone(state)
        }
        switch fallback {
        case .running: return .active
        case .decision: return .attention
        case .error: return .error
        case .done, .waiting, .stopped, .pending: return .idle
        }
    }

    /// Chooses text vs icon mode for BOTH lanes together so Xcode Cloud and Grok VM
    /// never render in mismatched styles at tight widths.
    private func pipelineLanesPair(
        xcc: LAAWorkBuildEnvLaneDisplay,
        xccTone: LAAWorkPipelineCardTone,
        grok: LAAWorkBuildEnvLaneDisplay,
        grokTone: LAAWorkPipelineCardTone,
        desktopBand: Bool
    ) -> some View {
        let ruleHeight: CGFloat = desktopBand
            ? LAASpace.s16 * LAAType.platformScale
            : LAASpace.s24
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 0) {
                pipelineLaneButton(xcc, tone: xccTone, icon: .cloud, desktopBand: desktopBand, iconOnly: false)
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(width: LAAStroke.rule * LAAType.platformScale, height: ruleHeight)
                    .accessibilityHidden(true)
                pipelineLaneButton(grok, tone: grokTone, icon: .mac, desktopBand: desktopBand, iconOnly: false)
            }
            HStack(alignment: .center, spacing: 0) {
                pipelineLaneButton(xcc, tone: xccTone, icon: .cloud, desktopBand: desktopBand, iconOnly: true)
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(width: LAAStroke.rule * LAAType.platformScale, height: ruleHeight)
                    .accessibilityHidden(true)
                pipelineLaneButton(grok, tone: grokTone, icon: .mac, desktopBand: desktopBand, iconOnly: true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func pipelineLaneButton(
        _ item: LAAWorkBuildEnvLaneDisplay,
        tone: LAAWorkPipelineCardTone,
        icon: LAAIcon,
        desktopBand: Bool,
        iconOnly: Bool
    ) -> some View {
        let iconSize = LAAIconSize.inline * LAAType.platformScale
        let laneMinHeight: CGFloat = desktopBand
            ? LAAWorkPipelineGeometry.desktopLaneHeight * LAAType.platformScale
            : LAASpacing.minimumRowHeight
        return Button {
            selectedLane = item.laneID
        } label: {
            HStack(alignment: .center, spacing: LAASpace.s4) {
                LAAWorkPipelineStateMark(tone: tone, onFocal: pipelineFocal)
                if iconOnly {
                    LAAIconImage(icon, size: iconSize)
                        .environment(\.laaIconMono, true)
                        .foregroundStyle(pipelineFocal ? LAAColor.ownBubbleText : (tone == .idle ? LAAColor.secondaryText : tone.metricColor))
                        .accessibilityHidden(true)
                } else {
                    Text(verbatim: item.laneName)
                        .laaTextStyle(.note)
                        .fontWeight(.medium)
                        .foregroundStyle(pipelineFocal ? LAAColor.ownBubbleText : (tone == .idle ? LAAColor.text : tone.metricColor))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, LAASpace.s8)
            .frame(maxWidth: .infinity, minHeight: laneMinHeight, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
        .accessibilityValue(Text(verbatim: item.accessibilityValue))
        .accessibilityHint(Text(verbatim: "ビルド環境の詳細を表示"))
        .accessibilityIdentifier("work.sessions.buildEnv.\(item.laneID.rawValue)")
    }

    private func laneCell(_ item: LAAWorkBuildEnvLaneDisplay) -> some View {
        Button {
            selectedLane = item.laneID
        } label: {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                LAAWorkStatusMark(status: item.mark)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                        Text(verbatim: item.laneName)
                            .laaTextStyle(.secondary)
                            .fontWeight(.medium)
                            .foregroundStyle(LAAColor.text)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: LAASpace.s4)
                        Text(verbatim: item.compactStatusLabel)
                            .laaTextStyle(.note)
                            .fontWeight(.medium)
                            .foregroundStyle(item.statusColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(verbatim: item.compactSubtitle)
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, LAASpace.s4)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
        .accessibilityValue(Text(verbatim: item.accessibilityValue))
        .accessibilityHint(Text(verbatim: "ビルド環境の詳細を表示"))
        .accessibilityIdentifier("work.sessions.buildEnv.\(item.laneID.rawValue)")
    }
}

private struct LAAWorkBuildEnvDetailSheet: View {
    let selectedLaneID: LAAWorkBuildEnvLaneID
    let poll: LAAWorkBuildEnvPollState

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let snapshot = poll.snapshot
        let ordered: [LAAWorkBuildEnvLaneID] = selectedLaneID == .xcodeCloud
            ? [.xcodeCloud, .grokMacVm]
            : [.grokMacVm, .xcodeCloud]

        VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: "Build Lanes")
                        .laaTextStyle(.heading)
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: "並列ビルド環境の状態（読取専用・ローカル台帳のみ）")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    if let snapshot {
                        ForEach(ordered) { laneID in
                            if laneID == .xcodeCloud {
                                xcodeCloudSection(snapshot.xcodeCloud)
                            } else {
                                grokVmSection(snapshot.grokMacVm)
                            }
                        }
                        macMiniSection(snapshot.macMini)
                    } else {
                        let text = poll.failure.map { LAAWorkBuildEnvPresentation.failureMessage($0) } ?? "状態未取得"
                        Text(verbatim: text)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(LAASpace.s24)
        .background(LAAColor.background)
        .accessibilityIdentifier("work.sessions.buildEnv.detail")
    }

    private func xcodeCloudSection(_ lane: LAAWorkBuildEnvSnapshot.XcodeCloudLane) -> some View {
        let style = LAAWorkBuildEnvPresentation.statusStyle(lane.state)
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            sectionHeader(
                title: "Xcode Cloud",
                subtitle: LAAWorkBuildEnvLaneID.xcodeCloud.roleSummary,
                status: style.label,
                color: style.color,
                mark: style.mark
            )
            metaRow("Policy", lane.budget.releaseOnlyDefault ? "リリース専用保全（非リリース既定ブロック）" : "予約保護")
            if let measured = lane.budget.measuredMinutes, let remaining = lane.budget.remainingFreeMinutes {
                metaRow("Budget", String(format: "%.1f / %.0f分 使用（残%.1f分）", measured, lane.budget.freeMinutes, remaining))
            }
            metaRow("Runs", "実行 \(lane.runningCount) · 待機 \(lane.queuedCount) · 停滞 \(lane.stuckCount)")
            ForEach(Array(lane.activeRuns.enumerated()), id: \.offset) { _, run in
                let started = LAAWorkBuildEnvPresentation.formattedDate(run.startedAt).map { " (\($0))" } ?? ""
                let stuck = run.stuck ? " [停滞]" : ""
                metaRow("Active", "\(run.app) · \(run.kind) · \(run.progress)\(stuck)\(started)")
            }
            if let last = lane.lastRun {
                let finished = LAAWorkBuildEnvPresentation.formattedDate(last.finishedAt).map { " (\($0))" } ?? ""
                metaRow("Last", "\(last.app) · \(last.kind) · \(last.status)\(finished)")
            }
        }
    }

    private func grokVmSection(_ lane: LAAWorkBuildEnvSnapshot.GrokVmLane) -> some View {
        let style = LAAWorkBuildEnvPresentation.statusStyle(lane.state)
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            sectionHeader(
                title: "Grok Build Mac VM",
                subtitle: LAAWorkBuildEnvLaneID.grokMacVm.roleSummary,
                status: style.label,
                color: style.color,
                mark: style.mark
            )
            metaRow("Boundary", lane.githubAppAuthorized ? "GitHub App認可済" : "公開 repo / fixture のみ（App未認可）")
            if let pct = lane.poolUsedPct {
                metaRow("Pool", String(format: "Premium 週次 %.1f%% 使用（追加課金 $0）", pct))
            }
            metaRow("Active", "\(lane.activeCount) 件稼働（並列可）")
            ForEach(Array(lane.activeJobs.enumerated()), id: \.offset) { _, job in
                let kindLabel = job.fixtureRepro ? "\(job.kind) (fixture)" : job.kind
                metaRow("Job", "\(job.app) · \(kindLabel)")
            }
            if let last = lane.lastReceipt {
                let recorded = LAAWorkBuildEnvPresentation.formattedDate(last.recordedAt).map { " (\($0))" } ?? ""
                metaRow("Last", "\(last.app) · \(last.kind) · \(last.status)\(recorded)")
            }
        }
    }

    private func macMiniSection(_ lane: LAAWorkBuildEnvSnapshot.MacMiniLane) -> some View {
        let style = LAAWorkBuildEnvPresentation.statusStyle(lane.state)
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            sectionHeader(
                title: "Mac mini Build Slot",
                subtitle: "Developer ID 署名・公証・Private repo 検証（同時1本）",
                status: style.label,
                color: style.color,
                mark: style.mark
            )
            if let holder = lane.holder {
                metaRow("Holder", "\(holder.priority) · \(holder.label ?? "build")")
            } else if lane.state == .idle {
                metaRow("Holder", "空き")
            } else {
                metaRow("Status", LAAWorkBuildEnvPresentation.reasonMessage(lane.reason))
            }
        }
    }

    private func sectionHeader(title: String, subtitle: String, status: String, color: Color, mark: LAAWorkStatus) -> some View {
        HStack(spacing: LAASpace.s8) {
            LAAWorkStatusMark(status: mark).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: title)
                    .laaTextStyle(.section)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: subtitle)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            Spacer(minLength: LAASpace.s8)
            Text(verbatim: status)
                .laaTextStyle(.secondary)
                .fontWeight(.medium)
                .foregroundStyle(color)
        }
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
            Text(verbatim: label)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(width: 72, alignment: .leading)
            Text(verbatim: value)
                .laaTextStyle(.secondary)
                .monospacedDigit()
                .foregroundStyle(LAAColor.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
