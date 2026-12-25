#if LAA_BUILD
import LAAKit
import SwiftUI

/// Single stage card in Today › Schedule's chronological 1-card-1-role flow strip
/// (`01 Done -> 02 Now -> 03 Next`). Per Iris design review H3, flow arrows are reserved
/// strictly for real temporal/role hand-offs (Schedule), never totals.
struct LAATodayFlowStage: Identifiable, Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case completed
        case active
        case upcoming
    }

    let id: String
    let number: String
    let roleLabel: String
    let headline: String
    let detail: String?
    let tone: Tone
    let isFocal: Bool
    let targetID: String?
}

/// Plain paper-ruled figure entry for Payments (`Paid | Upcoming | Total`) and Routine
/// (`Done | Now/Next | Left`) — zero arrows between totals (Iris H3).
struct LAATodayRuledMetric: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let value: String
    let detail: String?
    let emphasize: Bool
    let targetID: String?
}

/// Pure, testable projection for Today's chronological Schedule flow (`Done -> Now -> Next`)
/// and ruled summary figures for Payments and Routine.
/// Uses strictly `<` on `Date` (never `<=` or `>=`, per PROJECT-RULES.md rule 22).
enum LAATodayExecutionFlowModel {
    struct ScheduleSummary: Equatable, Sendable {
        let doneCount: Int
        let active: LAATodayFocusEntry?
        let next: LAATodayFocusEntry?
        let remainingCount: Int

        var stages: [LAATodayFlowStage] {
            let nowStage = LAATodayFlowStage(
                id: "02",
                number: "02",
                roleLabel: "Now",
                headline: active?.title ?? "Open",
                detail: active.map { LAATodayExecutionFlowModel.timeRange($0.start, $0.end) },
                tone: active != nil ? .active : .upcoming,
                isFocal: active != nil,
                targetID: active?.id
            )
            let nextStage = LAATodayFlowStage(
                id: "03",
                number: "03",
                roleLabel: "Next",
                headline: next?.title ?? "Clear",
                detail: next.map { LAATodayExecutionFlowModel.clockText($0.start) },
                tone: .upcoming,
                isFocal: active == nil && next != nil,
                targetID: next?.id
            )
            let doneStage = LAATodayFlowStage(
                id: "01",
                number: "01",
                roleLabel: "Done",
                headline: "\(doneCount)",
                detail: remainingCount > 0 ? "\(remainingCount) left" : "All set",
                tone: doneCount > 0 ? .completed : .upcoming,
                isFocal: false,
                targetID: nil
            )
            return [doneStage, nowStage, nextStage]
        }
    }

    /// Computes today's timed-event flow strictly using `<` comparisons on `Date`.
    static func scheduleSummary(
        events: [LAACalendarEvent],
        day: Date,
        now: Date,
        calendar: Calendar = .current
    ) -> ScheduleSummary {
        let timed = events
            .filter { !$0.allDay && calendar.isDate($0.start, inSameDayAs: day) }
            .sorted { lhs, rhs in
                if lhs.start < rhs.start { return true }
                if rhs.start < lhs.start { return false }
                return lhs.end < rhs.end
            }
            .map(LAATodayFocusEntry.init(event:))
        return scheduleSummary(entries: timed, now: now)
    }

    static func scheduleSummary(
        entries: [LAATodayFocusEntry],
        now: Date
    ) -> ScheduleSummary {
        let timed = entries
            .filter { !$0.allDay }
            .sorted { lhs, rhs in
                if lhs.start < rhs.start { return true }
                if rhs.start < lhs.start { return false }
                return lhs.end < rhs.end
            }

        var doneCount = 0
        var active: LAATodayFocusEntry?
        var upcoming: [LAATodayFocusEntry] = []

        for item in timed {
            if !(now < item.end) {
                doneCount += 1
            } else if item.isActive(at: now) {
                if active == nil { active = item }
            } else if item.isUpcoming(at: now) {
                upcoming.append(item)
            }
        }

        let remainingCount = (active == nil ? 0 : 1) + upcoming.count
        return ScheduleSummary(
            doneCount: doneCount,
            active: active,
            next: upcoming.first,
            remainingCount: remainingCount
        )
    }

    /// Plain ruled figures for Today › Payments (`Paid | Upcoming | Total`, zero flow arrows).
    static func paymentsMetrics(
        summary: LAAPaymentsMonthSummary,
        annualSum: Int?,
        showAnnual: Bool
    ) -> [LAATodayRuledMetric] {
        let paidCount = summary.occurrences.filter(\.isPaid).count
        let dueCount = summary.occurrences.count - paidCount
        let totalValue = showAnnual ? (annualSum ?? summary.totalYen) : summary.totalYen
        return [
            LAATodayRuledMetric(
                id: "paid",
                label: LAACopy.Today.paid,
                value: LAATodayPaymentsEngine.formatYen(summary.paidYen),
                detail: "\(paidCount)",
                emphasize: false,
                targetID: nil
            ),
            LAATodayRuledMetric(
                id: "upcoming",
                label: LAACopy.Today.upcoming,
                value: LAATodayPaymentsEngine.formatYen(summary.upcomingYen),
                detail: "\(dueCount)",
                emphasize: !showAnnual && summary.upcomingYen > 0,
                targetID: nil
            ),
            LAATodayRuledMetric(
                id: "total",
                label: showAnnual ? LAACopy.Today.yearLabel : LAACopy.Today.total,
                value: LAATodayPaymentsEngine.formatYen(totalValue),
                detail: "\(summary.itemCount)",
                emphasize: showAnnual || summary.upcomingYen == 0,
                targetID: nil
            ),
        ]
    }

    /// Plain ruled figures for Today › Routine (`Done | Now/Next | Left`, zero flow arrows).
    static func routineMetrics(
        items: [LAAOwnerRoutineItem],
        checkedIDs: Set<String>,
        now: Date,
        calendar: Calendar = .current
    ) -> [LAATodayRuledMetric] {
        let activeItems = items.filter { $0.status != "paused" }
        let doneCount = activeItems.filter { checkedIDs.contains($0.id) }.count
        let remainingItems = activeItems.filter { !checkedIDs.contains($0.id) }
        let comps = calendar.dateComponents([.hour, .minute], from: now)
        let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)

        let timedRemaining: [(item: LAAOwnerRoutineItem, start: Int, end: Int)] = remainingItems.compactMap { item in
            guard let t = item.time, let parsed = LAATodayRoutineEngine.parseTime(t) else { return nil }
            let start = parsed.hour * 60 + parsed.minute
            let duration = max(15, item.durationMinutes ?? 30)
            return (item, start, start + duration)
        }.sorted { $0.start < $1.start }

        let currentFocus: (item: LAAOwnerRoutineItem, label: String)? = {
            if let live = timedRemaining.first(where: { !(nowMinutes < $0.start) && nowMinutes < $0.end }) {
                return (live.item, "Now")
            }
            if let next = timedRemaining.first(where: { nowMinutes < $0.start }) {
                return (next.item, "Next")
            }
            if let fallback = remainingItems.first {
                return (fallback, "Next")
            }
            return nil
        }()

        return [
            LAATodayRuledMetric(
                id: "done",
                label: "Done",
                value: "\(doneCount)/\(activeItems.count)",
                detail: nil,
                emphasize: false,
                targetID: nil
            ),
            LAATodayRuledMetric(
                id: "focus",
                label: currentFocus?.label ?? "Done",
                value: currentFocus?.item.name ?? "All set",
                detail: currentFocus?.item.time,
                emphasize: currentFocus != nil,
                targetID: currentFocus?.item.id
            ),
            LAATodayRuledMetric(
                id: "left",
                label: "Left",
                value: "\(remainingItems.count)",
                detail: nil,
                emphasize: false,
                targetID: nil
            ),
        ]
    }

    private static let clockLock = NSLock()
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func clockText(_ date: Date) -> String {
        clockLock.lock()
        defer { clockLock.unlock() }
        return clockFormatter.string(from: date)
    }

    static func timeRange(_ start: Date, _ end: Date) -> String {
        "\(clockText(start))–\(clockText(end))"
    }
}

/// Compact 3-stage chronological flow strip (`01 Done -> 02 Now -> 03 Next`) for Schedule.
/// Preserves single teal focal surface, `r=8` medium card geometry, >= 12pt unscaled text (Iris H4),
/// zero shadows/gradients, and switches cleanly to a vertical stack at Accessibility Dynamic Type sizes.
struct LAATodayExecutionFlowStrip: View {
    let stages: [LAATodayFlowStage]
    let identifier: String
    var onSelectStage: ((LAATodayFlowStage) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.laaDesktop) private var desktop

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                        if index > 0 {
                            LAAFlowArrowConnector(axis: .vertical, label: nil)
                                .padding(.leading, LAASpace.s12)
                        }
                        stageCard(stage)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: LAASpace.s4) {
                    ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                        if index > 0 {
                            CompactRightArrow()
                                .stroke(LAAColor.link, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                                .frame(width: 14, height: 10)
                                .accessibilityHidden(true)
                        }
                        stageCard(stage)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func stageCard(_ stage: LAATodayFlowStage) -> some View {
        let cardContent = stageBody(stage)
        if let onSelectStage, stage.targetID != nil {
            Button { onSelectStage(stage) } label: { cardContent }
                .buttonStyle(LAATactilePressButtonStyle())
                .accessibilityIdentifier("\(identifier).\(stage.id)")
        } else {
            cardContent
                .accessibilityIdentifier("\(identifier).\(stage.id)")
        }
    }

    private func stageBody(_ stage: LAATodayFlowStage) -> some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
        let bg: Color = stage.isFocal ? LAAColor.ownBubble : LAAColor.surface
        let border: Color = stage.isFocal ? LAAColor.ownBubble : LAAColor.separator
        let primaryInk: Color = stage.isFocal ? LAAColor.ownBubbleText : LAAColor.text
        let mutedInk: Color = stage.isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.secondaryText
        let numberInk: Color = stage.isFocal ? LAAColor.ownBubbleText.opacity(0.84) : LAAColor.link

        let compactStrip = !desktop && !typeSize.isAccessibilitySize

        return VStack(alignment: .leading, spacing: LAASpace.s4) {
            if compactStrip {
                // Iris HF3: On the 3-column iPhone strip, keep `number + roleLabel` on line 1,
                // `headline` on line 2, and `detail` (`10:00–11:30`, `2 left`, `14:00`) on its own
                // compact >= 12pt monospaced-digit line so time ranges never clip to `10:00–1…`.
                HStack(alignment: .center, spacing: LAASpace.s4) {
                    Text(verbatim: stage.number)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(numberInk)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(verbatim: stage.roleLabel)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                        .foregroundStyle(mutedInk)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Text(verbatim: stage.headline)
                    .laaFont(LAAComponentToken.ProviderCard.windowValue, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)

                if let detail = stage.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                        .monospacedDigit()
                        .foregroundStyle(mutedInk)
                        .lineLimit(1)
                }
            } else {
                if let detail = stage.detail, !detail.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: LAASpace.s4) {
                            Text(verbatim: stage.number)
                                .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .semibold)
                                .monospacedDigit()
                                .foregroundStyle(numberInk)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(verbatim: stage.roleLabel)
                                .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                                .foregroundStyle(mutedInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: LAASpace.s4)
                            Text(verbatim: detail)
                                .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                                .monospacedDigit()
                                .foregroundStyle(mutedInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .center, spacing: LAASpace.s4) {
                                Text(verbatim: stage.number)
                                    .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .semibold)
                                    .monospacedDigit()
                                    .foregroundStyle(numberInk)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(verbatim: stage.roleLabel)
                                    .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                                    .foregroundStyle(mutedInk)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            Text(verbatim: detail)
                                .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                                .monospacedDigit()
                                .foregroundStyle(mutedInk)
                                .lineLimit(1)
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: LAASpace.s4) {
                        Text(verbatim: stage.number)
                            .laaFont(LAAComponentToken.ProviderCard.windowLabel, weight: .semibold)
                            .monospacedDigit()
                            .foregroundStyle(numberInk)
                        Text(verbatim: stage.roleLabel)
                            .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                            .foregroundStyle(mutedInk)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }

                Text(verbatim: stage.headline)
                    .laaFont(LAAComponentToken.ProviderCard.windowValue, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, desktop ? LAASpace.s12 : LAASpace.s8)
        .padding(.vertical, LAASpace.s8)
        .frame(
            maxWidth: .infinity,
            minHeight: desktop ? 44 : 48,
            maxHeight: typeSize.isAccessibilitySize ? nil : .infinity,
            alignment: .topLeading
        )
        .background(bg, in: shape)
        .overlay {
            shape.strokeBorder(border, lineWidth: LAAStroke.rule)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(stage.number) \(stage.roleLabel)"))
        .accessibilityValue(Text(verbatim: [stage.headline, stage.detail].compactMap { $0 }.joined(separator: ", ")))
    }

    private struct CompactRightArrow: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let midY = rect.midY
            let tipX = rect.maxX - 1
            p.move(to: CGPoint(x: rect.minX, y: midY))
            p.addLine(to: CGPoint(x: tipX, y: midY))
            p.move(to: CGPoint(x: tipX - 4, y: midY - 3.5))
            p.addLine(to: CGPoint(x: tipX, y: midY))
            p.addLine(to: CGPoint(x: tipX - 4, y: midY + 3.5))
            return p
        }
    }
}

/// Paper-grounded ruled summary row for Payments and Routine (Iris H3 & H4):
/// plain tabular figures separated by 1px rules on paper — zero boxes, zero arrows,
/// >= 12pt unscaled text, collapsing cleanly to a ruled stack at Accessibility sizes.
struct LAATodayRuledMetricsRow: View {
    let metrics: [LAATodayRuledMetric]
    let identifier: String
    var onSelectMetric: ((LAATodayRuledMetric) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.laaDesktop) private var desktop

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                .accessibilityHidden(true)

            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                        if index > 0 {
                            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                                .accessibilityHidden(true)
                        }
                        metricCell(metric)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                        if index > 0 {
                            Rectangle()
                                .fill(LAAColor.separator)
                                .frame(width: LAAStroke.rule)
                                .padding(.vertical, LAASpace.s8)
                                .accessibilityHidden(true)
                        }
                        metricCell(metric)
                    }
                }
            }

            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func metricCell(_ metric: LAATodayRuledMetric) -> some View {
        let cell = VStack(alignment: .leading, spacing: LAASpace.s4) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                Text(verbatim: metric.label)
                    .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                    .foregroundStyle(metric.emphasize ? LAAColor.link : LAAColor.secondaryText)
                    .lineLimit(1)
                if let detail = metric.detail, !detail.isEmpty {
                    Spacer(minLength: LAASpace.s4)
                    Text(verbatim: detail)
                        .laaFont(LAAComponentToken.ProviderCard.windowLabel)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
            }
            Text(verbatim: metric.value)
                .laaFont(LAAComponentToken.ProviderCard.windowValue, weight: metric.emphasize ? .semibold : .medium)
                .monospacedDigit()
                .foregroundStyle(metric.emphasize ? LAAColor.link : LAAColor.text)
                .lineLimit(1)
        }
        .padding(.horizontal, LAASpace.s8)
        .padding(.vertical, LAASpace.s8)
        .frame(maxWidth: .infinity, minHeight: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: metric.label))
        .accessibilityValue(Text(verbatim: [metric.value, metric.detail].compactMap { $0 }.joined(separator: ", ")))

        if let onSelectMetric, metric.targetID != nil {
            Button { onSelectMetric(metric) } label: { cell }
                .buttonStyle(LAATactilePressButtonStyle())
                .accessibilityIdentifier("\(identifier).\(metric.id)")
        } else {
            cell
                .accessibilityIdentifier("\(identifier).\(metric.id)")
        }
    }
}
#endif
