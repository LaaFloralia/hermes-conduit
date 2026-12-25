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

// MARK: - The ground between the two sheets

/// Today › Day's one `accentFill` surface (`DESIGN.md`: "青緑の面は1枚に1つまで"): what is on now or
/// next, seen in the opening between the week and the hours. `collapseProgress` `0` = open, `1` = the
/// sheets have joined over it (`LAATodayLiquidJoin`).
struct LAATodayLiquidFocusHeader: View {
    let focus: LAATodayFocusEntry?
    let isNow: Bool
    let now: Date
    let collapseProgress: CGFloat
    /// How far the ground runs past the content on both sides (the screen's edge on iPhone).
    var bleed: CGFloat = 0
    var doneCount: Int = 0
    var nextTitle: String? = nil
    var onSelectFocus: ((LAATodayFocusEntry) -> Void)? = nil

    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var progress: CGFloat { min(1, max(0, collapseProgress)) }
    private var cover: CGFloat { LAATodayLiquidJoin.smooth(0.12, 0.56, progress) }
    private var ground: LAATodayLiquidJoinShape {
        LAATodayLiquidJoinShape(progress: progress, liquid: !reduceMotion)
    }

    var body: some View {
        ground
            .fill(palette.accentFill)
            .overlay(alignment: .top) {
                bandContent
                    .padding(.horizontal, bleed)
                    .padding(.top, LAATodayLiquidJoin.corner)
                    .frame(height: LAATodayLiquidJoin.travel, alignment: .top)
                    // The words stay where they are; the sheet comes up over them, out of focus.
                    .blur(radius: reduceMotion ? 0 : 9 * cover)
                    .opacity(1 - Double(cover))
            }
            .mask { ground }
            .contentShape(Rectangle())
            .frame(height: LAATodayLiquidJoin.height(collapseProgress))
            .padding(.horizontal, -bleed)
            .allowsHitTesting(progress < 0.5)
            .accessibilityHidden(progress > 0.9)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("laa.today.liquidFocusHeader")
    }

    @ViewBuilder
    private var bandContent: some View {
        if let focus {
            Button { onSelectFocus?(focus) } label: {
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: isNow ? "Focus now" : "Up next")
                            .font(.system(size: LAACanvas.iphone.heading, weight: .semibold))
                            .lineLimit(1)
                        if doneCount > 0 {
                            Text(verbatim: "Done \(doneCount)")
                                .font(.system(size: LAACanvas.iphone.label, weight: .medium))
                                .monospacedDigit()
                                .opacity(0.76)
                                .lineLimit(1)
                        }
                        Spacer(minLength: LAASpace.s8)
                        Text(verbatim: Self.countdown(minutes: focus.remainingMinutes(at: now), isNow: isNow))
                            .font(.system(size: LAACanvas.iphone.small, weight: .medium))
                            .monospacedDigit()
                            .opacity(0.84)
                            .lineLimit(1)
                    }
                    HStack(spacing: LAASpace.s8) {
                        chip(focus.title, filled: true).layoutPriority(1)
                        chip(LAATodayTimeFormatter.range(start: focus.start, end: focus.end)).fixedSize()
                        if isNow, let nextTitle, !nextTitle.isEmpty {
                            chip("Next · \(nextTitle)")
                        } else if let location = focus.location, !location.isEmpty {
                            chip(location)
                        }
                    }
                }
                .foregroundStyle(palette.onAccent)
                .padding(.top, LAASpace.s16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func chip(_ text: String, filled: Bool = false) -> some View {
        Text(verbatim: text)
            .font(.system(size: LAACanvas.iphone.small, weight: filled ? .semibold : .medium))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(filled ? palette.accentFill : palette.onAccent)
            .padding(.horizontal, LAASpace.s12)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                .fill(palette.onAccent.opacity(filled ? 1 : 0.14)))
    }

    /// `25m left`, `in 1h 20m`; whole days once it is more than one away.
    static func countdown(minutes: Int, isNow: Bool) -> String {
        let span: String
        if minutes < 60 { span = "\(minutes)m" }
        else if minutes < 24 * 60 { span = minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m" }
        else { span = "\(minutes / (24 * 60))d" }
        return isNow ? "\(span) left" : "in \(span)"
    }
}

// MARK: - Time Formatting

private enum LAATodayTimeFormatter {
    private static let lock = NSLock()
    private static let hhmmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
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
}

extension View {
    /// Observes vertical scroll content offset on iOS 18+ / macOS 15+ while keeping iOS 17 builds clean.
    @ViewBuilder
    func laaVerticalScrollOffsetChange(taken: @escaping (_ left: CGFloat) -> Void = { _ in }, _ action: @escaping (CGFloat) -> Void) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            self.onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, offset in
                action(offset)
            }
            .onScrollPhaseChange { _, phase, context in
                guard phase == .tracking || phase == .interacting else { return }
                taken(context.geometry.contentSize.height - context.geometry.visibleRect.maxY)
            }
        } else {
            self
        }
    }
}
#endif
