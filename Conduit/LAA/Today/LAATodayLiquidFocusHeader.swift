#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Focus Entry & Chronological Timeline Row Models

/// Lightweight focus-block adapter convertible directly from `LAACalendarEvent`.
struct LAATodayFocusEntry: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let location: String?

    init(
        id: String,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        location: String? = nil
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
    }

    init(event: LAACalendarEvent) {
        self.id = event.id
        self.title = event.title
        self.start = event.start
        self.end = event.end
        self.allDay = event.allDay
        self.location = event.location
    }

    /// Active when `start <= now < end` expressed strictly with `<` (PROJECT-RULES.md rule 22).
    func isActive(at now: Date) -> Bool {
        !allDay && !(now < start) && now < end
    }

    /// Upcoming when `now < start`.
    func isUpcoming(at now: Date) -> Bool {
        !allDay && now < start
    }

    /// Remaining minutes until end (if active) or start (if upcoming).
    func remainingMinutes(at now: Date) -> Int {
        let target = isActive(at: now) ? end : start
        let delta = max(0, target.timeIntervalSince(now))
        return max(1, Int((delta / 60.0).rounded(.up)))
    }
}

/// Chronological day list row: either a timed calendar entry or a hairline dashed `BREAK` gap.
enum LAATodayTimelineRow: Identifiable, Equatable, Sendable {
    case entry(LAATodayFocusEntry)
    case breakGap(id: String, start: Date, end: Date, minutes: Int)

    var id: String {
        switch self {
        case .entry(let item):
            return "entry.\(item.id)"
        case .breakGap(let id, _, _, _):
            return id
        }
    }

    /// Builds a chronological list of timed events interleaved with `BREAK` dividers
    /// for gaps of at least `minimumBreakMinutes` (default `15`). Uses `<` only on `Date`.
    static func build(
        from entries: [LAATodayFocusEntry],
        minimumBreakMinutes: Int = 15
    ) -> [LAATodayTimelineRow] {
        let timed = entries
            .filter { !$0.allDay }
            .sorted { lhs, rhs in
                if lhs.start < rhs.start { return true }
                if rhs.start < lhs.start { return false }
                return lhs.end < rhs.end
            }

        var rows: [LAATodayTimelineRow] = []
        var latestEnd: Date?
        for item in timed {
            if let prevEnd = latestEnd, prevEnd < item.start {
                let gapSec = item.start.timeIntervalSince(prevEnd)
                let minutes = Int((gapSec / 60.0).rounded(.down))
                if minutes >= minimumBreakMinutes {
                    let gapID = "break.\(Int(prevEnd.timeIntervalSince1970)).\(Int(item.start.timeIntervalSince1970))"
                    rows.append(.breakGap(id: gapID, start: prevEnd, end: item.start, minutes: minutes))
                }
            }
            rows.append(.entry(item))
            if let prevEnd = latestEnd {
                if prevEnd < item.end {
                    latestEnd = item.end
                }
            } else {
                latestEnd = item.end
            }
        }
        return rows
    }

    /// Selects the active focus block or the earliest upcoming focus block for the hero band.
    /// Strictly uses `<` comparisons on `Date` (never `<=` or `>=`).
    static func focusCandidate(
        in entries: [LAATodayFocusEntry],
        at now: Date
    ) -> (entry: LAATodayFocusEntry, isNow: Bool)? {
        let timed = entries
            .filter { !$0.allDay }
            .sorted { $0.start < $1.start }

        if let active = timed.first(where: { $0.isActive(at: now) }) {
            return (active, true)
        }
        if let upcoming = timed.first(where: { $0.isUpcoming(at: now) }) {
            return (upcoming, false)
        }
        return nil
    }
}

// MARK: - Concave Liquid-Collapse Accent Band Shape

/// Hero accent band whose concave bottom lip smoothly melts flat (`collapseProgress: 0 -> 1`)
/// as the user scrolls into the chronological Day list (`@deslinz_` `2132815436857454790`).
struct LAALiquidConcaveBandShape: Shape {
    var topCornerRadius: CGFloat = LAARadius.card
    var concaveDepth: CGFloat = LAARadius.card
    var collapseProgress: CGFloat

    var animatableData: CGFloat {
        get { collapseProgress }
        set { collapseProgress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = min(1, max(0, collapseProgress))
        let topR = min(topCornerRadius, min(rect.width, rect.height) * 0.5)
        let dip = min(concaveDepth * (1 - t), rect.height * 0.35)
        let bottomY = rect.maxY

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + topR))
        p.addQuadCurve(to: CGPoint(x: rect.minX + topR, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - topR, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + topR), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: bottomY))

        if dip > 0.5 {
            // Concave inward ears that pull up cleanly into the flat list seam on scroll
            p.addQuadCurve(
                to: CGPoint(x: rect.maxX - dip, y: bottomY - dip),
                control: CGPoint(x: rect.maxX, y: bottomY - dip)
            )
            p.addLine(to: CGPoint(x: rect.minX + dip, y: bottomY - dip))
            p.addQuadCurve(
                to: CGPoint(x: rect.minX, y: bottomY),
                control: CGPoint(x: rect.minX, y: bottomY - dip)
            )
        } else {
            p.addLine(to: CGPoint(x: rect.minX, y: bottomY))
        }
        p.closeSubpath()
        return p
    }
}

// MARK: - Liquid-Collapse "FOCUS NOW" Header Band

/// Single `accentFill` (`#00585E`) hero band on Today › Day (`DESIGN.md`: "青緑の面は1枚に1つまで")
/// with `onAccent` (`#F6F2E9`) typography and scroll-driven liquid collapse (`collapseProgress: 0...1`).
struct LAATodayLiquidFocusHeader: View {
    let focus: LAATodayFocusEntry?
    let isNow: Bool
    let now: Date
    /// Normalized scroll collapse progress (`0` = expanded hero, `1` = melted away).
    let collapseProgress: CGFloat
    var onSelectFocus: ((LAATodayFocusEntry) -> Void)? = nil

    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var clampedProgress: CGFloat { min(1, max(0, collapseProgress)) }
    private var contentOpacity: Double { max(0, 1.0 - Double(clampedProgress) * 1.45) }

    var body: some View {
        let expandedHeight: CGFloat = focus == nil ? 88 : 136
        let currentHeight = max(0, expandedHeight * (1.0 - clampedProgress))
        let effectiveConcave: CGFloat = reduceMotion ? 0 : LAARadius.card

        ZStack(alignment: .topLeading) {
            if currentHeight > 1 {
                LAALiquidConcaveBandShape(
                    topCornerRadius: LAARadius.card,
                    concaveDepth: effectiveConcave,
                    collapseProgress: reduceMotion ? 1 : clampedProgress
                )
                .fill(palette.accentFill)

                bandContent
                    .opacity(contentOpacity)
                    .scaleEffect(
                        x: 1.0,
                        y: reduceMotion ? 1.0 : max(0.88, 1.0 - clampedProgress * 0.12),
                        anchor: .top
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: currentHeight, alignment: .top)
        .clipped()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.today.liquidFocusHeader")
    }

    @ViewBuilder
    private var bandContent: some View {
        if let focus {
            Button {
                onSelectFocus?(focus)
            } label: {
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    HStack(alignment: .center, spacing: LAASpace.s8) {
                        Text(verbatim: isNow ? "FOCUS NOW" : "UP NEXT")
                            .font(.system(size: LAACanvas.iphone.label, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(palette.onAccent.opacity(0.84))
                            .lineLimit(1)

                        Spacer(minLength: LAASpace.s8)

                        Text(verbatim: "\(focus.remainingMinutes(at: now))m")
                            .font(.system(size: LAACanvas.iphone.label, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.onAccent)
                            .padding(.horizontal, LAASpace.s8)
                            .padding(.vertical, LAASpace.s4)
                            .overlay {
                                RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                                    .strokeBorder(palette.onAccent.opacity(0.45), lineWidth: LAAStroke.rule)
                            }
                    }

                    Text(verbatim: focus.title)
                        .font(.system(size: LAACanvas.iphone.heading, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: LAATodayTimeFormatter.range(start: focus.start, end: focus.end))
                            .font(.system(size: LAACanvas.iphone.small, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.onAccent.opacity(0.9))
                            .lineLimit(1)

                        if let location = focus.location, !location.isEmpty {
                            Text(verbatim: location)
                                .font(.system(size: LAACanvas.iphone.small, weight: .regular))
                                .foregroundStyle(palette.onAccent.opacity(0.76))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .padding(.horizontal, LAASpace.s16)
                .padding(.top, LAASpace.s16)
                .padding(.bottom, LAASpace.s24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: "FOCUS NOW")
                        .font(.system(size: LAACanvas.iphone.label, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(palette.onAccent.opacity(0.82))
                    Text(verbatim: "Clear Day")
                        .font(.system(size: LAACanvas.iphone.heading, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                }
                Spacer(minLength: LAASpace.s8)
            }
            .padding(.horizontal, LAASpace.s16)
            .padding(.top, LAASpace.s16)
            .padding(.bottom, LAASpace.s24)
        }
    }
}

// MARK: - Tear-Off Today Badge (7-Day Strip Cell)

/// Tactile tear-off calendar tile for Today in the 7-day strip: top binding bar,
/// tabular day number, zero drop shadows, crisp `LAAStroke.rule` outline, `44pt` / `28pt` hit target.
struct LAATodayTearOffBadge: View {
    let weekdayLabel: String
    let dayNumber: String
    let isSelected: Bool
    let isToday: Bool
    let hasEvents: Bool
    let action: () -> Void

    @Environment(\.laaPalette) private var palette

    var body: some View {
        let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
        let shape = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)

        Button(action: action) {
            VStack(spacing: 0) {
                // Tear-off top binding rail (only accentuated on Today)
                Rectangle()
                    .fill(isToday ? palette.accent : palette.rule.opacity(0.5))
                    .frame(height: isToday ? LAASpace.s4 : LAAStroke.rule)

                VStack(spacing: LAASpace.s4) {
                    Text(verbatim: weekdayLabel)
                        .font(.system(size: LAACanvas.iphone.label, weight: .medium))
                        .foregroundStyle(isSelected || isToday ? palette.accent : palette.textMuted)
                        .lineLimit(1)

                    Text(verbatim: dayNumber)
                        .font(.system(size: LAACanvas.iphone.body, weight: isSelected || isToday ? .semibold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? palette.accent : palette.text)
                        .lineLimit(1)

                    Circle()
                        .fill(hasEvents ? palette.accent : Color.clear)
                        .frame(width: LAASpace.s4, height: LAASpace.s4)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, LAASpace.s8)
                .frame(maxWidth: .infinity)
            }
            .frame(minWidth: hit, minHeight: hit)
            .background(
                shape.fill(isSelected ? palette.selection : (isToday ? palette.surface : palette.wash.opacity(0.65)))
            )
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    isSelected || isToday ? palette.accent : palette.rule,
                    lineWidth: isToday ? LAAStroke.icon : LAAStroke.rule
                )
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: isToday ? "Today \(dayNumber)" : "\(weekdayLabel) \(dayNumber)"))
    }
}

// MARK: - Complete Scroll-Driven Day Schedule Container

/// Drop-in chronological Day view for `LAATodayCalendarGlassViews`:
/// pairs the 7-day tear-off strip with the scroll-collapsing `LAATodayLiquidFocusHeader`
/// and full chronological schedule rows with tabular `HH:MM` timestamps and dashed `BREAK` dividers.
struct LAATodayLiquidDayScheduleView: View {
    let weekDays: [Date]
    let selectedDate: Date
    let entries: [LAATodayFocusEntry]
    var now: Date = Date()
    let onSelectDate: (Date) -> Void
    let onSelectEntry: (LAATodayFocusEntry) -> Void

    @Environment(\.laaPalette) private var palette
    @State private var collapseProgress: CGFloat = 0

    private static let collapseDistance: CGFloat = 112

    private var focusCandidate: (entry: LAATodayFocusEntry, isNow: Bool)? {
        LAATodayTimelineRow.focusCandidate(in: entries, at: now)
    }

    private var timelineRows: [LAATodayTimelineRow] {
        LAATodayTimelineRow.build(from: entries)
    }

    var body: some View {
        VStack(spacing: LAASpace.s12) {
            weekStripRow
            LAATodayLiquidFocusHeader(
                focus: focusCandidate?.entry,
                isNow: focusCandidate?.isNow ?? false,
                now: now,
                collapseProgress: collapseProgress,
                onSelectFocus: onSelectEntry
            )

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(timelineRows.enumerated()), id: \.element.id) { index, row in
                        switch row {
                        case .entry(let item):
                            if index > 0 {
                                Rectangle()
                                    .fill(palette.rule)
                                    .frame(height: LAAStroke.rule)
                            }
                            scheduleRow(item)
                        case .breakGap(_, _, _, let minutes):
                            breakDividerRow(minutes: minutes)
                        }
                    }
                }
                .padding(.horizontal, LAASpace.s16)
                .padding(.bottom, LAASpace.s32)
            }
            .laaVerticalScrollOffsetChange { rawOffset in
                let offset = max(0, rawOffset)
                collapseProgress = min(1, max(0, offset / Self.collapseDistance))
            }
        }
        .padding(.horizontal, LAASpace.s16)
        .background(palette.bg.ignoresSafeArea())
        .accessibilityIdentifier("laa.today.liquidDaySchedule")
    }

    private var weekStripRow: some View {
        let cal = Calendar.current
        return HStack(spacing: LAASpace.s4) {
            ForEach(weekDays, id: \.timeIntervalSince1970) { day in
                let isSelected = cal.isDate(day, inSameDayAs: selectedDate)
                let isToday = cal.isDateInToday(day)
                let hasEvents = entries.contains { cal.isDate($0.start, inSameDayAs: day) }
                LAATodayTearOffBadge(
                    weekdayLabel: LAATodayTimeFormatter.weekdayShort(day),
                    dayNumber: LAATodayTimeFormatter.dayNumber(day),
                    isSelected: isSelected,
                    isToday: isToday,
                    hasEvents: hasEvents
                ) {
                    onSelectDate(day)
                }
            }
        }
    }

    private func scheduleRow(_ item: LAATodayFocusEntry) -> some View {
        let active = item.isActive(at: now)
        let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea

        return Button {
            onSelectEntry(item)
        } label: {
            HStack(alignment: .top, spacing: LAASpace.s12) {
                Rectangle()
                    .fill(active ? palette.accent : palette.rule)
                    .frame(width: active ? LAAStroke.ruleStrong : LAAStroke.rule)
                    .padding(.vertical, LAASpace.s4)

                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: item.title)
                        .font(.system(size: LAACanvas.iphone.body, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? palette.accent : palette.text)
                        .lineLimit(2)

                    if let location = item.location, !location.isEmpty {
                        Text(verbatim: location)
                            .font(.system(size: LAACanvas.iphone.small, weight: .regular))
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: LAASpace.s12)

                VStack(alignment: .trailing, spacing: LAASpace.s4) {
                    Text(verbatim: LAATodayTimeFormatter.hhmm(item.start))
                        .font(.system(size: LAACanvas.iphone.small, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(active ? palette.accent : palette.text)
                    Text(verbatim: LAATodayTimeFormatter.hhmm(item.end))
                        .font(.system(size: LAACanvas.iphone.label, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(palette.textMuted)
                }
            }
            .padding(.vertical, LAASpace.s12)
            .frame(minHeight: hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("laa.today.day.row.\(item.id)")
    }

    private func breakDividerRow(minutes: Int) -> some View {
        HStack(spacing: LAASpace.s8) {
            LAADashedHairline()
                .stroke(palette.rule, style: StrokeStyle(lineWidth: LAAStroke.rule, dash: [4, 4]))
                .frame(height: LAAStroke.rule)

            Text(verbatim: "BREAK")
                .font(.system(size: LAACanvas.iphone.label, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(palette.textMuted)

            Text(verbatim: "\(minutes)m")
                .font(.system(size: LAACanvas.iphone.label, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(palette.textMuted)

            LAADashedHairline()
                .stroke(palette.rule, style: StrokeStyle(lineWidth: LAAStroke.rule, dash: [4, 4]))
                .frame(height: LAAStroke.rule)
        }
        .padding(.vertical, LAASpace.s12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Break \(minutes) minutes"))
    }
}

// MARK: - Hairline Dash Shape & Time Formatting Helpers

private struct LAADashedHairline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

private enum LAATodayTimeFormatter {
    private static let lock = NSLock()
    private static let hhmmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func hhmm(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return hhmmFormatter.string(from: date)
    }

    static func range(start: Date, end: Date) -> String {
        "\(hhmm(start)) – \(hhmm(end))"
    }

    static func weekdayShort(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return weekdayFormatter.string(from: date).uppercased()
    }

    static func dayNumber(_ date: Date) -> String {
        let day = Calendar.current.component(.day, from: date)
        return "\(day)"
    }
}

extension View {
    /// Observes vertical scroll content offset on iOS 18+ / macOS 15+ while keeping iOS 17 builds clean.
    @ViewBuilder
    func laaVerticalScrollOffsetChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            self.onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, offset in
                action(offset)
            }
        } else {
            self
        }
    }
}
#endif
