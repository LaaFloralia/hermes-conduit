#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

// MARK: - Spiral Calendar Page-Turn Geometry

/// Geometry of one calendar leaf turning over the spiral binding.
/// Pure value geometry without shaders, gradients, or shadows (`laa-design check` clean).
/// `curl` 0→1 lifts the fold from the foot of the page to the binding;
/// `tuck` 0→1 drops the turned leaf behind the binding.
struct LAAPaymentsPageTurn: Equatable, Sendable {
    /// Curl cylinder radius as a share of page height (measured from reference video `2135395547121176906`).
    static let curlRadius = 0.08
    static let maxTiltDegrees = 4.8
    static let creaseHeight = 12.0

    var curl: Double
    var tuck: Double
    /// Largest visible share of the turned leaf, bounded by available room above the binding.
    var flapLimit: Double

    var clampedCurl: Double { min(1, max(0, curl)) }
    var clampedTuck: Double { min(1, max(0, tuck)) }
    var isResting: Bool { clampedCurl == 0 || clampedTuck == 1 }
    /// The spiral rings pass in front of the leaf once the fold reaches the binding.
    var ringsInFront: Bool { clampedCurl > 0.97 }

    static func flapLimit(roomAbove: Double, pageHeight: Double) -> Double {
        guard pageHeight > 0 else { return 0 }
        return min(0.55, max(0, roomAbove / pageHeight))
    }

    private var slope: Double {
        let degrees = Self.maxTiltDegrees * min(1, clampedCurl / 0.15) * (1 - clampedCurl).squareRoot()
        return tan(degrees * .pi / 180)
    }

    func foldY(x: Double, in size: CGSize) -> Double {
        size.height * (1 - clampedCurl) + slope * (size.width / 2 - x)
    }

    func flapHeight(in size: CGSize) -> Double {
        let turned = max(0, clampedCurl - .pi * Self.curlRadius)
        return size.height * min(flapLimit, turned) * (1 - clampedTuck)
    }
}

/// The flat portion of the turning calendar page above the moving fold line.
struct LAAPaymentsLeafShape: Shape {
    var turn: LAAPaymentsPageTurn

    var animatableData: AnimatablePair<Double, Double> {
        get { .init(turn.curl, turn.tuck) }
        set { turn.curl = newValue.first; turn.tuck = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let bleed = 20.0
        return Path { path in
            path.move(to: CGPoint(x: -bleed, y: -bleed))
            path.addLine(to: CGPoint(x: rect.width + bleed, y: -bleed))
            path.addLine(to: CGPoint(x: rect.width + bleed, y: turn.foldY(x: rect.width + bleed, in: rect.size)))
            path.addLine(to: CGPoint(x: -bleed, y: turn.foldY(x: -bleed, in: rect.size)))
            path.closeSubpath()
        }
    }
}

/// The visible underside of the turning leaf (`.back`) and the crease band along the fold (`.crease`).
struct LAAPaymentsFlapShape: Shape {
    enum Part { case back, crease }

    var turn: LAAPaymentsPageTurn
    var part: Part
    var cornerRadius: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { .init(turn.curl, turn.tuck) }
        set { turn.curl = newValue.first; turn.tuck = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let flap = turn.flapHeight(in: rect.size)
        // Before any of the back shows, the crease alone marks the lifting bottom edge.
        let lifting = min(LAAPaymentsPageTurn.creaseHeight, turn.clampedCurl * rect.height * 0.4) * (1 - turn.clampedTuck)
        let height = part == .crease ? min(LAAPaymentsPageTurn.creaseHeight, max(flap, lifting)) : flap
        guard height > 0.5 else { return Path() }
        let reach = min(1, flap / (0.55 * rect.height)) * height / max(height, flap)
        let left = -rect.width * 0.035 * reach
        let right = rect.width * (1 + 0.012 * reach)
        func point(_ x: Double, _ rise: Double) -> CGPoint {
            CGPoint(x: x, y: turn.foldY(x: x, in: rect.size) - rise)
        }
        return Path { path in
            path.move(to: point(0, 0))
            if part == .crease {
                path.addLine(to: point(left, height))
                path.addLine(to: point(right, height))
            } else {
                let radius = min(cornerRadius, height * 0.45)
                path.addArc(tangent1End: point(left, height), tangent2End: point(right, height), radius: radius)
                path.addArc(tangent1End: point(right, height), tangent2End: point(rect.width, 0), radius: radius)
            }
            path.addLine(to: point(rect.width, 0))
            path.closeSubpath()
        }
    }
}

// MARK: - Interruptible Cell-Anchored Day Detail Reveal

/// Opens the inline date detail anchored to the tapped cell's lower edge and collapses back into it.
/// Only the clip aperture moves: content behind it is laid out once at final size so amounts never shift.
struct LAAPaymentsDetailReveal: Shape {
    /// Aperture spreads to full width within 24 pt before the first line of text appears,
    /// ensuring no amount is ever clipped horizontally.
    static let spreadHeight = 24.0

    /// 0 = collapsed on the tapped cell, 1 = open across the full page width.
    var progress: Double
    /// Horizontal span of the tapped cell in the detail panel's coordinate space.
    var cell: ClosedRange<Double>

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    static func span(progress: Double, cell: ClosedRange<Double>, in size: CGSize) -> ClosedRange<Double> {
        let open = min(1, max(0, progress))
        let spread = min(1, size.height * open / spreadHeight)
        let left = cell.lowerBound * (1 - spread)
        return left...max(left, cell.upperBound + (size.width - cell.upperBound) * spread)
    }

    func path(in rect: CGRect) -> Path {
        let span = Self.span(progress: progress, cell: cell, in: rect.size)
        let height = rect.height * min(1, max(0, progress))
        return Path(CGRect(x: span.lowerBound, y: 0, width: span.upperBound - span.lowerBound, height: height))
    }
}

/// Hosts one inline date detail under a calendar week row.
/// Opening and closing drive the same interpolated `progress` state so tapping mid-open
/// retargets the running spring smoothly from its current position without jump or dropped callbacks.
struct LAAPaymentsDetailHost<Content: View>: View {
    let isOpen: Bool
    let fullHeight: Double
    let cell: ClosedRange<Double>
    let animation: Animation?
    let forcedProgress: Double?
    let onClosed: () -> Void
    @ViewBuilder let content: Content

    @State private var progress = 0.0
    /// Read inside the animation completion so a reversed close never tears down an open panel.
    @State private var wantsOpen = false

    private var activeProgress: Double {
        if let forcedProgress { return min(1, max(0, forcedProgress)) }
        return min(1, max(0, progress))
    }

    var body: some View {
        content
            .frame(height: fullHeight, alignment: .top)
            .clipShape(LAAPaymentsDetailReveal(progress: activeProgress, cell: cell))
            .frame(height: fullHeight * activeProgress, alignment: .top)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { geo in
                    let sp = LAAPaymentsDetailReveal.span(
                        progress: activeProgress,
                        cell: cell,
                        in: CGSize(width: geo.size.width, height: fullHeight)
                    )
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: max(0, sp.upperBound - sp.lowerBound), height: LAAStroke.rule)
                        .offset(x: sp.lowerBound)
                }
                .frame(height: LAAStroke.rule)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onAppear {
                if let forcedProgress {
                    progress = forcedProgress
                    wantsOpen = forcedProgress > 0
                } else {
                    move(isOpen)
                }
            }
            .onChange(of: isOpen) { _, open in
                guard forcedProgress == nil else { return }
                move(open)
            }
    }

    private func move(_ open: Bool) {
        wantsOpen = open
        if let animation {
            withAnimation(animation, completionCriteria: .logicallyComplete) {
                progress = open ? 1 : 0
            } completion: {
                if !open, !wantsOpen { onClosed() }
            }
        } else {
            progress = open ? 1 : 0
            if !open, !wantsOpen { onClosed() }
        }
    }
}

// MARK: - Calendar Grid, Sort & Filter Pure Engine

enum LAAPaymentsSortMode: String, CaseIterable, Identifiable, Sendable {
    case byDate
    case byAmount

    var id: String { rawValue }

    var title: String {
        switch self {
        case .byDate: LAACopy.Today.byDate
        case .byAmount: LAACopy.Today.byAmount
        }
    }
}

enum LAAPaymentsSourceFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case company
    case personal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: LAACopy.Today.all
        case .company: LAACopy.Today.companySource
        case .personal: LAACopy.Today.personalSource
        }
    }

    func matches(_ source: LAAPaymentSource) -> Bool {
        switch self {
        case .all: true
        case .company: source == .ledger
        case .personal: source == .personal
        }
    }
}

struct LAAPaymentsListGroups: Equatable, Sendable {
    let primaryIsPaidOnly: Bool
    let primary: [LAAPaymentOccurrence]
    let secondaryPaid: [LAAPaymentOccurrence]

    var isEmpty: Bool { primary.isEmpty && secondaryPaid.isEmpty }
}

enum LAAPaymentsRelativeDay: Equatable, Sendable {
    case yesterday
    case today
    case tomorrow
}

enum LAAPaymentsHeroPeriod: Equatable, Sendable {
    case currentMonth
    case futureMonth
    case pastMonth
    case annual
}

enum LAAPaymentsCalendarGrid {
    struct Slot: Identifiable, Equatable, Sendable {
        let id: String
        let day: Int
        let isOutsideMonth: Bool
        let isToday: Bool
        let occurrences: [LAAPaymentOccurrence]
        let column: Int
        let weekIndex: Int
    }

    static let minimumWeeks = 5

    /// Builds Monday-first week rows from `LAAPaymentsMonthSummary`, filling leading/trailing
    /// outside-month dates and preserving a minimum of 5 rows (e.g. February 2027).
    /// Leaves `LAAPaymentsMonthSummary.cells` unmodified.
    static func weeks(
        from summary: LAAPaymentsMonthSummary,
        cal: Calendar = LAATodayPaymentsEngine.calendar
    ) -> [[Slot]] {
        let leadingCount = LAATodayPaymentsEngine.mondayFirstOffset(year: summary.year, month: summary.month, cal: cal)
        let daysCount = LAATodayPaymentsEngine.daysInMonth(year: summary.year, month: summary.month, cal: cal)
        let prev = LAATodayPaymentsEngine.shiftMonth(year: summary.year, month: summary.month, by: -1)
        let prevDays = LAATodayPaymentsEngine.daysInMonth(year: prev.year, month: prev.month, cal: cal)

        let todayDay = summary.cells.first(where: \.isToday)?.day
        let rawSlots = leadingCount + daysCount
        let weekCount = max(minimumWeeks, (rawSlots + 6) / 7)
        let totalSlots = weekCount * 7

        var flat: [Slot] = []
        flat.reserveCapacity(totalSlots)
        for index in 0..<totalSlots {
            let weekIndex = index / 7
            let column = index % 7
            let rawDay = index - leadingCount + 1
            if rawDay < 1 {
                let dayNumber = prevDays + rawDay
                flat.append(Slot(
                    id: "out-prev-\(summary.monthKey)-\(dayNumber)",
                    day: dayNumber,
                    isOutsideMonth: true,
                    isToday: false,
                    occurrences: [],
                    column: column,
                    weekIndex: weekIndex
                ))
            } else if rawDay > daysCount {
                let dayNumber = rawDay - daysCount
                flat.append(Slot(
                    id: "out-next-\(summary.monthKey)-\(dayNumber)",
                    day: dayNumber,
                    isOutsideMonth: true,
                    isToday: false,
                    occurrences: [],
                    column: column,
                    weekIndex: weekIndex
                ))
            } else {
                flat.append(Slot(
                    id: "in-\(summary.monthKey)-\(rawDay)",
                    day: rawDay,
                    isOutsideMonth: false,
                    isToday: todayDay == rawDay,
                    occurrences: summary.scheduledByDay[rawDay] ?? [],
                    column: column,
                    weekIndex: weekIndex
                ))
            }
        }

        return stride(from: 0, to: flat.count, by: 7).map { start in
            Array(flat[start..<min(start + 7, flat.count)])
        }
    }

    /// Resolves `(weekIndex, column)` for an in-month day number in `weeks`.
    static func position(of day: Int, in weeks: [[Slot]]) -> (week: Int, column: Int)? {
        for week in weeks {
            if let match = week.first(where: { !$0.isOutsideMonth && $0.day == day }) {
                return (match.weekIndex, match.column)
            }
        }
        return nil
    }

    /// Classifies hero period using pure integer YM math (never `Date <=` or `Date >=`).
    static func heroPeriod(
        year: Int,
        month: Int,
        showAnnual: Bool,
        today: Date,
        cal: Calendar = LAATodayPaymentsEngine.calendar
    ) -> LAAPaymentsHeroPeriod {
        if showAnnual { return .annual }
        let nowYM = LAATodayPaymentsEngine.yearMonth(from: today, cal: cal)
        let targetCode = year * 100 + month
        let todayCode = nowYM.year * 100 + nowYM.month
        if targetCode == todayCode { return .currentMonth }
        return targetCode > todayCode ? .futureMonth : .pastMonth
    }

    /// Relative day within the current month only, computed strictly from integer YMD components.
    static func relativeDay(
        year: Int,
        month: Int,
        day: Int,
        today: Date,
        cal: Calendar = LAATodayPaymentsEngine.calendar
    ) -> LAAPaymentsRelativeDay? {
        let c = cal.dateComponents([.year, .month, .day], from: today)
        guard c.year == year, c.month == month, let todayDay = c.day else { return nil }
        switch day - todayDay {
        case 0: return .today
        case 1: return .tomorrow
        case -1: return .yesterday
        default: return nil
        }
    }

    /// Groups and sorts monthly occurrences without dropping any item matching `filter`.
    static func groupAndSort(
        occurrences: [LAAPaymentOccurrence],
        sort: LAAPaymentsSortMode,
        filter: LAAPaymentsSourceFilter
    ) -> LAAPaymentsListGroups {
        let filtered = occurrences.filter { filter.matches($0.payment.source) }
        switch sort {
        case .byDate:
            let upcoming = filtered.filter { !$0.isPaid }.sorted(by: compareByDate)
            let paid = filtered.filter(\.isPaid).sorted(by: compareByDate)
            if upcoming.isEmpty && !paid.isEmpty {
                return LAAPaymentsListGroups(primaryIsPaidOnly: true, primary: paid, secondaryPaid: [])
            }
            return LAAPaymentsListGroups(primaryIsPaidOnly: false, primary: upcoming, secondaryPaid: paid)
        case .byAmount:
            let sorted = filtered.sorted(by: compareByAmount)
            return LAAPaymentsListGroups(primaryIsPaidOnly: false, primary: sorted, secondaryPaid: [])
        }
    }

    private static func compareByDate(_ lhs: LAAPaymentOccurrence, _ rhs: LAAPaymentOccurrence) -> Bool {
        let ld = lhs.day ?? 99
        let rd = rhs.day ?? 99
        if ld != rd { return ld < rd }
        let ly = lhs.amountYen ?? -1
        let ry = rhs.amountYen ?? -1
        if ly != ry { return ly > ry }
        return lhs.payment.name.localizedStandardCompare(rhs.payment.name) == .orderedAscending
    }

    private static func compareByAmount(_ lhs: LAAPaymentOccurrence, _ rhs: LAAPaymentOccurrence) -> Bool {
        let ly = lhs.amountYen ?? -1
        let ry = rhs.amountYen ?? -1
        if ly != ry { return ly > ry }
        let ld = lhs.day ?? 99
        let rd = rhs.day ?? 99
        if ld != rd { return ld < rd }
        return lhs.payment.name.localizedStandardCompare(rhs.payment.name) == .orderedAscending
    }
}
#endif
