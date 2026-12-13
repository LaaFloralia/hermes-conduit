#if LAA_BUILD
import LAAKit
import SwiftUI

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
    @State private var snapshot: LAAReviewerSnapshot?
    @State private var loading = true
    @State private var showingActivity = false

    private var visible: Bool {
        bridge.status == .paired && (desktop || tabActive) && LAAAppActivityState.shouldPoll(
            scenePhase: phase, isOnScreen: onScreen, desktop: desktop)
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

    var body: some View {
        Button { showingActivity = true } label: {
            HStack(spacing: compact ? LAASpace.s4 : LAASpace.s8) {
                LAAStaffThinkingBadge(profile: "laa-reviewer", size: compact ? 20 : 24)
                Text(verbatim: LAAStaff.reviewer.name)
                    .laaTextStyle(compact ? .secondary : .body)
                    .fontWeight(compact ? .medium : .regular)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: true, vertical: false)
                if !inline { Spacer(minLength: LAASpace.s4) }
                LAAWorkStatusMark(status: mark).accessibilityHidden(true)
                Text(verbatim: summary).laaTextStyle(.secondary).monospacedDigit()
                    .foregroundStyle(LAAColor.link).lineLimit(1).multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: inline, vertical: false)
            }
            .frame(maxWidth: inline ? nil : .infinity, minHeight: compact ? 34 : LAASpacing.minimumRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Veritas · " + AppLocalization.string("Activity")))
        .accessibilityValue(Text(verbatim: summary))
        .accessibilityIdentifier("work.sessions.reviewer")
        .sheet(isPresented: $showingActivity) {
            LAAReviewerActivity(snapshot: snapshot, summary: summary, tally: tally).laaSheetSize(.form)
        }
        .task(id: "\(bridge.revision)-\(visible)") {
            guard bridge.status == .paired else { snapshot = nil; loading = false; return }
            guard visible else { return }
            loading = snapshot == nil
            while !Task.isCancelled {
                let next: LAAReviewerSnapshot? = try? await bridge.read("/v1/sessions/reviewer")
                guard !Task.isCancelled else { return }
                if next != snapshot { snapshot = next }
                loading = false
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
