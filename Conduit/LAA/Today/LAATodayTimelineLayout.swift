#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

/// Pure timeline positioning calculations for Today's CollectUI Day timeline (`D`)
/// and Week horizontal matrix (`W`). Kept free of UI state so overlap packing,
/// clamping, `now` line placement, and initial scroll hour are deterministically tested.
enum LAATodayTimelineLayout {
    struct PlacedEvent: Identifiable, Equatable {
        let id: String
        let event: LAACalendarEvent
        /// Minutes from local midnight (`0..<1440`).
        let startMinutes: Double
        /// Visual duration in minutes (clamped to `minimumVisualMinutes` for legibility).
        let durationMinutes: Double
        /// Zero-based side-by-side column index within overlapping siblings.
        let column: Int
        /// Total columns shared by this overlap cluster (>= 1).
        let columnCount: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.startMinutes == rhs.startMinutes
                && lhs.durationMinutes == rhs.durationMinutes
                && lhs.column == rhs.column && lhs.columnCount == rhs.columnCount
        }
    }

    struct DayPlan {
        let allDay: [LAACalendarEvent]
        let timed: [PlacedEvent]
    }

    static let minutesPerDay: Double = 24 * 60
    static let minimumVisualMinutes: Double = 32

    /// Splits a day's overlapping events into all-day items and column-packed timed blocks.
    static func plan(events: [LAACalendarEvent], for day: Date, calendar: Calendar = .current) -> DayPlan {
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
            return DayPlan(allDay: [], timed: [])
        }
        let matching = events.filter { $0.overlaps(start: dayStart, end: dayEnd) }
        let allDay = matching.filter(\.allDay)

        struct RawInterval {
            let event: LAACalendarEvent
            let startMin: Double
            let endMin: Double
        }

        let timedRaw: [RawInterval] = matching
            .filter { !$0.allDay }
            .map { event in
                let clampedStart = event.start < dayStart ? dayStart : event.start
                let clampedEnd = dayEnd < event.end ? dayEnd : event.end
                let startMin = max(0, min(minutesPerDay - minimumVisualMinutes,
                                          clampedStart.timeIntervalSince(dayStart) / 60.0))
                let rawDuration = max(0, clampedEnd.timeIntervalSince(clampedStart) / 60.0)
                let visualDuration = min(minutesPerDay - startMin, max(minimumVisualMinutes, rawDuration))
                return RawInterval(event: event, startMin: startMin, endMin: startMin + visualDuration)
            }
            .sorted { lhs, rhs in
                if lhs.startMin != rhs.startMin { return lhs.startMin < rhs.startMin }
                if lhs.endMin != rhs.endMin { return lhs.endMin > rhs.endMin }
                return lhs.event.id < rhs.event.id
            }

        guard !timedRaw.isEmpty else { return DayPlan(allDay: allDay, timed: []) }

        // Group mutually overlapping events into connected clusters, then assign columns greedily.
        var placed: [PlacedEvent] = []
        var clusterStart = 0
        while clusterStart < timedRaw.count {
            var clusterEnd = clusterStart + 1
            var maxEnd = timedRaw[clusterStart].endMin
            while clusterEnd < timedRaw.count && timedRaw[clusterEnd].startMin < maxEnd {
                maxEnd = max(maxEnd, timedRaw[clusterEnd].endMin)
                clusterEnd += 1
            }

            let slice = timedRaw[clusterStart..<clusterEnd]
            var columnEnds: [Double] = []
            var assigned: [(RawInterval, Int)] = []
            for item in slice {
                if let reusable = columnEnds.firstIndex(where: { !(item.startMin < $0) }) {
                    columnEnds[reusable] = item.endMin
                    assigned.append((item, reusable))
                } else {
                    assigned.append((item, columnEnds.count))
                    columnEnds.append(item.endMin)
                }
            }

            let totalColumns = max(1, columnEnds.count)
            for (item, col) in assigned {
                placed.append(PlacedEvent(
                    id: item.event.id,
                    event: item.event,
                    startMinutes: item.startMin,
                    durationMinutes: item.endMin - item.startMin,
                    column: col,
                    columnCount: totalColumns
                ))
            }
            clusterStart = clusterEnd
        }

        return DayPlan(allDay: allDay, timed: placed)
    }

    /// Minutes elapsed since local midnight when `day` is the same local day as `now`; otherwise nil.
    static func nowMinutes(now: Date, on day: Date, calendar: Calendar = .current) -> Double? {
        guard calendar.isDate(now, inSameDayAs: day) else { return nil }
        let start = calendar.startOfDay(for: day)
        return max(0, min(minutesPerDay, now.timeIntervalSince(start) / 60.0))
    }

    /// Picks the initial hour to scroll to when opening a day timeline so `now` or the
    /// first event is framed immediately in the viewport (matching CollectUI's open state).
    static func defaultScrollHour(events: [LAACalendarEvent], now: Date, on day: Date,
                                  calendar: Calendar = .current) -> Int {
        let dayPlan = plan(events: events, for: day, calendar: calendar)
        if let minutes = nowMinutes(now: now, on: day, calendar: calendar) {
            let nowHour = Int(minutes / 60.0)
            // Late-night launches (< 06:00) jump to the morning's first timed event when present
            // so the user immediately sees today's schedule instead of empty overnight hours.
            if nowHour < 6, let first = dayPlan.timed.first, first.startMinutes >= 6 * 60 {
                return max(0, min(19, Int(first.startMinutes / 60.0) - 1))
            }
            return max(0, min(19, nowHour - 1))
        }
        if let first = dayPlan.timed.first {
            return max(0, min(19, Int(first.startMinutes / 60.0) - 1))
        }
        return 8
    }
}

/// Pure horizontal track placement for CollectUI's 7-row Week Matrix (`W`).
enum LAATodayWeekMatrixLayout {
    struct Bar: Identifiable, Equatable {
        let id: String
        let event: LAACalendarEvent
        /// Horizontal start fraction in `0...1` across the 24-hour row.
        let startFraction: Double
        /// Horizontal end fraction in `0...1` across the 24-hour row.
        let endFraction: Double
        /// Zero-based vertical lane index within the row when events overlap.
        let lane: Int
        /// Total lanes in the row (>= 1).
        let laneCount: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && abs(lhs.startFraction - rhs.startFraction) < 0.0001
                && abs(lhs.endFraction - rhs.endFraction) < 0.0001
                && lhs.lane == rhs.lane && lhs.laneCount == rhs.laneCount
        }
    }

    /// Minimum horizontal span (~75 min) so short meetings stay legible and tappable.
    static let minimumSpanFraction: Double = 75.0 / LAATodayTimelineLayout.minutesPerDay

    static func bars(events: [LAACalendarEvent], for day: Date, calendar: Calendar = .current) -> [Bar] {
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return [] }
        let matching = events
            .filter { $0.overlaps(start: dayStart, end: dayEnd) }
            .sorted { lhs, rhs in
                if lhs.allDay != rhs.allDay { return lhs.allDay && !rhs.allDay }
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.id < rhs.id
            }

        guard !matching.isEmpty else { return [] }

        var laneEnds: [Double] = []
        var items: [(LAACalendarEvent, Double, Double, Int)] = []
        for event in matching {
            let startFrac: Double
            let endFrac: Double
            if event.allDay {
                startFrac = 0.04
                endFrac = 0.96
            } else {
                let s = event.start < dayStart ? dayStart : event.start
                let e = dayEnd < event.end ? dayEnd : event.end
                let rawStart = max(0, min(1 - minimumSpanFraction, s.timeIntervalSince(dayStart) / 86400.0))
                let rawEnd = min(1, max(rawStart + minimumSpanFraction, e.timeIntervalSince(dayStart) / 86400.0))
                startFrac = rawStart
                endFrac = rawEnd
            }
            if let freeLane = laneEnds.firstIndex(where: { !(startFrac < $0) }) {
                laneEnds[freeLane] = endFrac
                items.append((event, startFrac, endFrac, freeLane))
            } else {
                items.append((event, startFrac, endFrac, laneEnds.count))
                laneEnds.append(endFrac)
            }
        }

        let totalLanes = max(1, laneEnds.count)
        return items.map { event, s, e, lane in
            Bar(id: event.id, event: event, startFraction: s, endFraction: e, lane: lane, laneCount: totalLanes)
        }
    }
}

/// Harmonized calendar accent resolver: maps Google Calendar hex colours cleanly
/// into soft surface tints and borders while keeping text in LAA's accessible palette.
enum LAATodayCalendarPalette {
    static func accent(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar]) -> Color {
        guard let hex = calendars.first(where: { $0.id == event.calendarId })?.color,
              let value = UInt(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else {
            return LAAColor.link
        }
        // laa-design:allow hard-colour calendar-provided-event-colour
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    static func cardTint(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar],
                         colorScheme: ColorScheme) -> Color {
        accent(for: event, in: calendars).opacity(colorScheme == .dark ? 0.24 : 0.14)
    }

    static func cardBorder(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar],
                           colorScheme: ColorScheme) -> Color {
        accent(for: event, in: calendars).opacity(colorScheme == .dark ? 0.50 : 0.34)
    }
}
#endif
