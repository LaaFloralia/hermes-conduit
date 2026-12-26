#if LAA_BUILD
import LAAKit
import SwiftUI

/// Stage 03 of the Sessions pipeline: running sessions and the two Dots seats as one button,
/// whose sheet shows every running source.
///
/// Polls `GET /v1/sessions/dots` independently of `GET /v1/sessions` using a
/// conditional weak ETag so steady-state refreshes emit 304 and zero SwiftUI
/// writes, and never alters the Sessions list failure banner or model choices.
struct LAAWorkDotsStrip: View {
    let isVisible: Bool
    var refreshToken: Int = 0
    var isFocal = false
    var runningSessions: [LAAWorkSession] = []
    var compute: LAAReviewerSnapshot.Compute? = nil
    var hasLoadedSessions: Bool = true
    /// Seats at work, or nil while they are unread.
    var onLiveDotsCountChange: ((Int?) -> Void)? = nil
    var onOpenSession: ((String) -> Void)? = nil
    #if DEBUG
    var previewSnapshot: LAAWorkDotsSnapshot? = nil
    #endif

    @EnvironmentObject private var bridge: LAABridgeSession
    @State private var poll = LAAWorkDotsPollState()
    @State private var ageSignature = ""
    @State private var showingSheet = false
    @State private var pendingOpenSessionID: String?

    private var activeFixture: LAAWorkDotsSnapshot? {
        #if DEBUG
        return previewSnapshot ?? LAAWorkDotsFixture.launched
        #else
        return nil
        #endif
    }

    private var effectivePoll: LAAWorkDotsPollState {
        if let fixture = activeFixture {
            var state = LAAWorkDotsPollState()
            state.apply(.updated(fixture, etag: nil))
            return state
        }
        return poll
    }

    private var shouldPoll: Bool {
        LAAWorkDotsPresentation.shouldPoll(
            paired: bridge.status == .paired,
            isVisible: isVisible,
            hasFixture: activeFixture != nil
        )
    }

    var body: some View {
        let _ = ageSignature
        let current = effectivePoll
        let metric = LAAWorkPipelinePresentation.swarms(
            runningSessions: runningSessions.count,
            dotsPoll: current,
            hasLoadedSessions: hasLoadedSessions
        )

        Button {
            showingSheet = true
        } label: {
            LAAWorkPipelineNode(stage: .swarms, metric: metric, isFocal: isFocal, isSelected: showingSheet)
        }
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: LAAWorkPipelineStage.swarms.desktopTitle))
        .accessibilityValue(Text(verbatim: metric.accessibilityValue))
        .accessibilityHint(Text(verbatim: "稼働状態の詳細を表示"))
        .accessibilityIdentifier("work.sessions.pipeline.swarms")
        .onChange(of: LAAWorkPipelinePresentation.liveDotsCount(in: current.snapshot), initial: true) { _, count in
            onLiveDotsCountChange?(count)
        }
        .sheet(isPresented: $showingSheet, onDismiss: {
            if let sessionID = pendingOpenSessionID {
                pendingOpenSessionID = nil
                onOpenSession?(sessionID)
            }
        }) {
            LAAWorkDotsDetailSheet(
                poll: effectivePoll,
                runningSessions: runningSessions,
                sessionsLoaded: hasLoadedSessions,
                compute: compute,
                onOpenSession: onOpenSession == nil ? nil : { sessionID in
                    pendingOpenSessionID = sessionID
                }
            )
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
                let outcome = await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: poll.requestETag)
                guard !Task.isCancelled else { return }
                guard bridge.deviceID == requestedDeviceID else { return }
                var next = poll
                next.apply(outcome)
                if next != poll { poll = next }
                let nextAge = LAAWorkDotsPresentation.ageSignature(for: next, now: Date())
                if ageSignature != nextAge { ageSignature = nextAge }
                guard let delay = LAAWorkDotsPoll.nextDelaySeconds(after: next.failure) else { return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }
}

extension LAAWorkDotsSeatID: Identifiable {
    var id: String { rawValue }
}

private struct LAAWorkDotsDetailSheet: View {
    let poll: LAAWorkDotsPollState
    let runningSessions: [LAAWorkSession]
    let sessionsLoaded: Bool
    let compute: LAAReviewerSnapshot.Compute?
    var onOpenSession: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let now = Date()
        let ds1214 = runningSessions.filter(LAAWorkSwarmSummary.isDS1214)
        let others = runningSessions.filter { !LAAWorkSwarmSummary.isDS1214($0) }

        VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: "Active Swarms")
                        .laaTextStyle(.heading)
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: "Sessions・Dots・WebGemini・DS1214・Colab の稼働状態（読取専用）")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    LAAWorkLiveComputeBlock(compute: compute, now: now)
                    sessionsSection("Running Sessions", others)
                    ForEach([LAAWorkDotsSeatID.pro, .plus]) { seatID in
                        seatSection(LAAWorkDotsPresentation.display(seatID: seatID, poll: poll, now: now), now: now)
                    }
                    sessionsSection("DS1214", ds1214)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(LAASpace.s24)
        .background(LAAColor.background)
        .accessibilityIdentifier("work.sessions.dots.detail")
    }

    private func sessionsSection(_ title: String, _ sessions: [LAAWorkSession]) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: title)
                    .laaTextStyle(.section)
                    .foregroundStyle(LAAColor.text)
                Spacer(minLength: LAASpace.s8)
                Text(verbatim: sessionsLoaded ? "\(sessions.count)" : LAAWorkPipelineMetric.unread)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(sessions.isEmpty ? LAAColor.secondaryText : LAAColor.link)
            }
            ForEach(Array(sessions.prefix(5))) { session in
                let row = HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                    Text(verbatim: LAAShape.normal)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.link)
                        .accessibilityHidden(true)
                    if let ref = LAAWorkRef.display(session.ref) {
                        Text(verbatim: ref)
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(verbatim: session.name)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: LAASpace.s4)
                    if onOpenSession != nil {
                        LAAIconImage(.externalLink, size: LAAIconSize.inline * LAAType.platformScale)
                            .environment(\.laaIconMono, true)
                            .foregroundStyle(LAAColor.link)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                .contentShape(Rectangle())

                if let onOpenSession {
                    Button {
                        dismiss()
                        onOpenSession(session.id)
                    } label: {
                        row
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("work.sessions.swarms.openSession.\(session.id)")
                } else {
                    row
                }
            }
        }
    }

    private func seatSection(_ item: LAAWorkDotsSeatDisplay, now: Date) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            HStack(spacing: LAASpace.s8) {
                LAAWorkStatusMark(status: item.mark).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: item.seatName)
                        .laaTextStyle(.section)
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: item.seatID.roleSummary)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: LAASpace.s8)
                Text(verbatim: item.statusLabel)
                    .laaTextStyle(.secondary)
                    .fontWeight(.medium)
                    .foregroundStyle(item.statusColor)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
            .accessibilityValue(Text(verbatim: item.accessibilityValue))
            .accessibilityIdentifier("work.sessions.dots.\(item.seatID.rawValue)")
            Text(verbatim: item.detailSummary)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            metaRow("Caller", item.callerLabel)
            metaRow("Target", item.targetLabel)
            if let seat = item.rawSeat {
                metaRow("Kind", LAAWorkDotsPresentation.workKindLabel(seat.workKind))
                metaRow("Evidence", LAAWorkDotsPresentation.evidenceLabel(seat.evidence))
                if let started = LAAWorkDotsPresentation.exactDate(seat.startedAt) {
                    metaRow("Started", started)
                }
                if let queueSummary = queueDetail(seat.queue) {
                    metaRow("Queue", queueSummary)
                }
                if let windowMs = seat.source.staleAfterMs, windowMs > 0 {
                    metaRow("Fresh", "\(windowMs / 60_000)分")
                }
            }
            if let exact = item.exactTimestamp {
                let age = item.ageLabel.map { "（\($0)）" } ?? ""
                metaRow("Observed", "\(exact)\(age)")
            } else {
                metaRow("Observed", "未取得")
            }

            if let sessionID = item.openableSessionID, let onOpenSession {
                Button {
                    dismiss()
                    onOpenSession(sessionID)
                } label: {
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: "Open Session")
                            .laaTextStyle(.secondary)
                            .fontWeight(.medium)
                            .foregroundStyle(LAAColor.link)
                        Spacer(minLength: 0)
                        LAAIconImage(.externalLink, size: LAAIconSize.inline * LAAType.platformScale)
                            .foregroundStyle(LAAColor.link)
                    }
                    .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("work.sessions.dots.openSession.\(sessionID)")
            }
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

    private func queueDetail(_ queue: LAAWorkDotsSeat.Queue) -> String? {
        switch queue.status {
        case .ok:
            guard let pending = queue.pending else { return nil }
            var parts = ["待機 \(pending)"]
            if let adviser = queue.adviserPending, adviser > 0 {
                parts.append("Adviser \(adviser)")
            }
            if let blocked = queue.blocked, blocked > 0 {
                parts.append("前提待ち \(blocked)")
            }
            return parts.joined(separator: " · ")
        case .unconfigured:
            return nil
        case .permissionDenied:
            return "参照権限がありません"
        case .corrupt:
            return "キュー破損"
        case .unreadable, .unknown:
            return "読み取り不可"
        }
    }
}
#endif
