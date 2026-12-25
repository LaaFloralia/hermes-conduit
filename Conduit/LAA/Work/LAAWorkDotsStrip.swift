#if LAA_BUILD
import LAAKit
import SwiftUI

/// Compact, always-visible single-row read-only status strip for the two Dots
/// seats (`Dots1` and `Dots2`), mounted in both iPhone and Mac Sessions headers.
///
/// Polls `GET /v1/sessions/dots` independently of `GET /v1/sessions` using a
/// conditional weak ETag so steady-state refreshes emit 304 and zero SwiftUI
/// writes, and never alters the Sessions list failure banner or model choices.
struct LAAWorkDotsStrip: View {
    let isVisible: Bool
    var refreshToken: Int = 0
    var showTopRule: Bool = true
    var pipelineCard: Bool = false
    var pipelineFocal: Bool = false
    var runningSessions: [LAAWorkSession] = []
    var runningCountOverride: Int? = nil
    var hasLoadedSessions: Bool = true
    var onActiveDotsCountChange: ((Int) -> Void)? = nil
    var onOpenSession: ((String) -> Void)? = nil
    #if DEBUG
    var previewSnapshot: LAAWorkDotsSnapshot? = nil
    #endif

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var poll = LAAWorkDotsPollState()
    @State private var ageSignature = ""
    @State private var selectedSeat: LAAWorkDotsSeatID?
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

    private var runningCount: Int {
        runningCountOverride ?? runningSessions.count
    }

    var body: some View {
        let _ = ageSignature
        let now = Date()
        let current = effectivePoll
        let pro = LAAWorkDotsPresentation.display(seatID: .pro, poll: current, now: now)
        let plus = LAAWorkDotsPresentation.display(seatID: .plus, poll: current, now: now)
        let metric = LAAWorkPipelinePresentation.swarms(
            runningSessions: runningCount,
            dotsPoll: current,
            hasLoadedSessions: hasLoadedSessions
        )

        let activeDots = LAAWorkPipelinePresentation.activeDotsCount(in: current.snapshot) ?? 0

        Group {
            if pipelineCard && !LAAWorkPipelinePresentation.usesFallbackLayout(for: typeSize) {
                pipelineCardView(metric: metric, pro: pro, plus: plus)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if showTopRule {
                        Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                    }
                    HStack(alignment: .center, spacing: 0) {
                        seatCell(pro)
                            .padding(.trailing, LAASpace.s8)
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(width: LAAStroke.rule, height: 28)
                            .accessibilityHidden(true)
                        seatCell(plus)
                            .padding(.leading, LAASpace.s8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(Text(verbatim: metric.accessibilityValue))
        .accessibilityIdentifier("work.sessions.dots")
        .onChange(of: activeDots, initial: true) { _, nextCount in
            onActiveDotsCountChange?(nextCount)
        }
        .sheet(item: $selectedSeat, onDismiss: {
            if let sessionID = pendingOpenSessionID {
                pendingOpenSessionID = nil
                onOpenSession?(sessionID)
            }
        }) { seatID in
            LAAWorkDotsDetailSheet(
                selectedSeatID: seatID,
                poll: effectivePoll,
                runningSessions: runningSessions,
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

    private func pipelineCardView(
        metric: LAAWorkPipelineMetric,
        pro: LAAWorkDotsSeatDisplay,
        plus: LAAWorkDotsSeatDisplay
    ) -> some View {
        ZStack {
            LAAWorkPipelineCardContent(stage: .swarms, metric: metric, desktop: desktop, isFocal: pipelineFocal)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                pipelineSeatHitHalf(pro)
                pipelineSeatHitHalf(plus)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .laaWorkPipelineCard(tone: metric.tone, isFocal: pipelineFocal, isFocused: selectedSeat != nil)
    }

    private func pipelineSeatHitHalf(_ item: LAAWorkDotsSeatDisplay) -> some View {
        Button {
            selectedSeat = item.seatID
        } label: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
        .accessibilityValue(Text(verbatim: item.accessibilityValue))
        .accessibilityHint(Text(verbatim: "稼働状態の詳細を表示"))
        .accessibilityIdentifier("work.sessions.dots.\(item.seatID.rawValue)")
    }

    private func seatCell(_ item: LAAWorkDotsSeatDisplay) -> some View {
        Button {
            selectedSeat = item.seatID
        } label: {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                LAAWorkStatusMark(status: item.mark)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                        Text(verbatim: item.seatName)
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
                        if let age = item.ageLabel {
                            Text(verbatim: age)
                                .laaTextStyle(.note)
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    Text(verbatim: item.compactSubtitle)
                        .laaTextStyle(.note)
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
        .accessibilityHint(Text(verbatim: "稼働状態の詳細を表示"))
        .accessibilityIdentifier("work.sessions.dots.\(item.seatID.rawValue)")
    }
}

extension LAAWorkDotsSeatID: Identifiable {
    var id: String { rawValue }
}

private struct LAAWorkDotsDetailSheet: View {
    let selectedSeatID: LAAWorkDotsSeatID
    let poll: LAAWorkDotsPollState
    var runningSessions: [LAAWorkSession] = []
    var onOpenSession: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let now = Date()
        let ordered: [LAAWorkDotsSeatID] = selectedSeatID == .pro ? [.pro, .plus] : [.plus, .pro]

        VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: "Active Swarms")
                        .laaTextStyle(.heading)
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: "実行中のセッションと Dots1・Dots2 の稼働状態（読取専用）")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    if !runningSessions.isEmpty {
                        runningSessionsSection
                    }
                    ForEach(ordered) { seatID in
                        seatSection(LAAWorkDotsPresentation.display(seatID: seatID, poll: poll, now: now), now: now)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(LAASpace.s24)
        .background(LAAColor.background)
        .accessibilityIdentifier("work.sessions.dots.detail")
    }

    private var runningSessionsSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: "Running Sessions")
                    .laaTextStyle(.section)
                    .foregroundStyle(LAAColor.text)
                Spacer(minLength: LAASpace.s8)
                Text(verbatim: "\(runningSessions.count)")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
            }
            ForEach(Array(runningSessions.prefix(5))) { session in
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
