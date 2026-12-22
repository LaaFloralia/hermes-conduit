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
    let tally: LAAWorkReviewerTally
    var compact = false
    var inline = false
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaWindowOnScreen) private var onScreen
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @State private var poll = LAAWorkReviewerPollState()
    @State private var loading = true
    @State private var showingActivity = false

    private var snapshot: LAAReviewerSnapshot? { poll.snapshot }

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

    private var summary: String {
        let label = switch snapshot?.state {
        case "running": AppLocalization.string("Running")
        case "idle": AppLocalization.string("waiting")
        case "queued": AppLocalization.string("Queued")
        case "deferred": AppLocalization.string("Retry") + " · " + AppLocalization.string("waiting")
        case "limited": AppLocalization.string("Limited")
        case "disabled": AppLocalization.string("Off")
        case "stale": AppLocalization.string("Last synced \(LAAWorkPresentation.date(snapshot?.checkedAt))")
        default: loading ? AppLocalization.string("Checking…") : AppLocalization.string("Unavailable")
        }
        return label + (snapshot?.displayedCount.map { " · \($0)" } ?? "")
    }

    private var mark: LAAWorkStatus {
        switch snapshot?.state {
        case "running": .running
        case "stale", "unavailable": .error
        case nil: loading ? .pending : .error
        case "disabled": .stopped
        case "limited": .decision
        default: .pending
        }
    }

    /// Compact reviewer pill keeps the HIG minimum row/tap height (`>= 44pt` on iPhone).
    static func minimumTapHeight(compact: Bool) -> CGFloat {
        LAASpacing.minimumRowHeight
    }

    private var reviewerButton: some View {
        Button { showingActivity = true } label: {
            HStack(spacing: LAASpace.s8) {
                LAAStaffThinkingBadge(profile: "laa-reviewer", size: compact ? 20 : 24)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: LAAStaff.reviewer.name)
                        .laaTextStyle(.secondary).fontWeight(.medium).foregroundStyle(LAAColor.text)
                    HStack(spacing: LAASpace.s4) {
                        LAAWorkStatusMark(status: mark).accessibilityHidden(true)
                        Text(verbatim: summary).laaTextStyle(.secondary).monospacedDigit()
                            .foregroundStyle(LAAColor.link).lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.minimumTapHeight(compact: compact), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Veritas · " + AppLocalization.string("Activity")))
        .accessibilityValue(Text(verbatim: summary))
        .accessibilityIdentifier("work.sessions.reviewer")
        .sheet(isPresented: $showingActivity) {
            LAAReviewerActivity(snapshot: snapshot, summary: summary, tally: tally).laaSheetSize(.form)
        }
    }

    private var colabMeter: some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: "Colab · Ultra 2").fontWeight(.medium)
                if let usage = snapshot?.ultra2 {
                    Text(verbatim: "\(usage.active)/\(usage.limit)").foregroundStyle(LAAColor.link)
                }
            }
            if let usage = snapshot?.ultra2 {
                let balance = usage.balance.formatted(.number.precision(.fractionLength(0...1)))
                let rate = usage.rate.formatted(.number.precision(.fractionLength(0...2)))
                Text(verbatim: "\(balance) CU · \(rate)/h")
                    .foregroundStyle(LAAColor.link).lineLimit(2)
            } else {
                Text(verbatim: "—").foregroundStyle(LAAColor.text)
            }
        }
        .laaTextStyle(.secondary).monospacedDigit()
        .frame(maxWidth: .infinity, minHeight: Self.minimumTapHeight(compact: compact), alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work.sessions.colab.ultra2")
    }

    var body: some View {
        HStack(alignment: .center, spacing: LAASpace.s8) {
            reviewerButton
            Divider().frame(height: LAASpacing.minimumRowHeight)
            colabMeter
        }
        .frame(minWidth: inline ? 340 : nil)
        .task(id: "\(bridge.revision)-\(visible)") {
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
    let summary: String
    let tally: LAAWorkReviewerTally
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(spacing: LAASpace.s12) {
                LAAStaffThinkingBadge(profile: "laa-reviewer", size: LAASpace.s48)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: LAAStaff.reviewer.name).laaTextStyle(.heading).foregroundStyle(LAAColor.text)
                    Text(verbatim: AppLocalization.string("Review") + " · " + summary)
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    if !tally.isEmpty { LAAWorkReviewerActivityStrip(tally: tally) }
                    if let snapshot {
                        if let checked = snapshot.checkedAt {
                            detail(AppLocalization.string("Status") + " · " + LAAWorkPresentation.date(checked))
                            if let open = snapshot.open {
                                let retry = AppLocalization.string("Retry") + " · \(snapshot.deferred ?? 0)"
                                detail(AppLocalization.string("Queue") + " · \(open)   " + retry)
                            }
                        }
                        if let last = snapshot.lastArchivedAt, !snapshot.events.contains(where: { $0.kind == "archived" }) {
                            detail(AppLocalization.string("Archived") + " · " + LAAWorkPresentation.date(last))
                        }
                        ForEach(snapshot.events) { event in
                            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                            LAAReviewerEventRow(event: event)
                        }
                        if snapshot.events.isEmpty && snapshot.checkedAt != nil { detail(AppLocalization.string("Waiting for activity…")) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(LAASpace.s24)
        .background(LAAColor.background)
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
    }
}

private struct LAAReviewerEventRow: View {
    let event: LAAReviewerSnapshot.Event

    private var title: String {
        switch event.kind {
        case "started": AppLocalization.string("Worker started") + " · \(event.count)"
        case "archived": AppLocalization.string("Archived") + " · \(event.count)"
        case "finished": AppLocalization.string("Run") + " · " + AppLocalization.string("Finished")
        case "timeout": AppLocalization.string("Delegate timeout")
        case "launch_failed": AppLocalization.string("Start") + " · " + AppLocalization.string("Failed")
        case "failed": AppLocalization.string("Interrupted")
        default: AppLocalization.string("Unknown")
        }
    }

    private var status: LAAWorkStatus {
        switch event.kind {
        case "archived": .done
        case "timeout", "failed", "launch_failed": .error
        default: .pending
        }
    }

    var body: some View {
        HStack(spacing: LAASpace.s12) {
            LAAWorkStatusMark(status: status).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: title).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                Text(verbatim: LAAWorkPresentation.date(event.at)).laaTextStyle(.secondary)
                    .monospacedDigit().foregroundStyle(LAAColor.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
