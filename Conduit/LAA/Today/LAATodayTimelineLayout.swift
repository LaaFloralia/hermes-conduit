#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

/// Pure timeline positioning calculations for Today's Day timeline (`D`)
/// and Week horizontal matrix (`W`). Delegates Day overlap packing and
/// local time-axis stretching to `LAATodayOverlapPacking`.
enum LAATodayTimelineLayout {
    struct PlacedEvent: Identifiable, Equatable {
        let id: String
        let event: LAACalendarEvent
        /// Minutes from local midnight (`0..<1440`).
        let startMinutes: Double
        /// Logical end minutes from local midnight (`startMinutes...1440`).
        let endMinutes: Double
        /// Logical duration in minutes (`endMinutes - startMinutes`).
        let durationMinutes: Double
        /// Zero-based side-by-side column index within the row/cluster (`0..<columnCount`).
        let column: Int
        /// Total columns shared by this block's row/cluster (`1...maxColumns`).
        let columnCount: Int
        /// Zero-based row within a wrapped overlap cluster (`0` when side-by-side).
        let row: Int
        /// Total rows in the cluster (`1` when side-by-side, `>= 2` when wrapped).
        let rowCount: Int
        /// True when this block sits inside a wrapped multi-row cluster.
        let isWrapped: Bool
        /// Top Y coordinate on the piecewise time scale.
        let y: Double
        /// Block height in points (always `>= minBlockHeight`).
        let height: Double

        /// Compact tabular time range per SPEC.md (`08:30–11:00`, en dash, no spaces).
        var timeRangeLabel: String {
            "\(LAATodayOverlapPacking.formatClock(startMinutes))–\(LAATodayOverlapPacking.formatClock(endMinutes))"
        }

        /// Horizontal `(x, width)` relative to canvas left edge.
        func horizontalFrame(canvasWidth: Double, columnGap: Double = LAATodayOverlapPacking.defaultColumnGap) -> (x: Double, width: Double) {
            let cols = max(1, columnCount)
            let width = max(0, (canvasWidth - columnGap * Double(cols - 1)) / Double(cols))
            let x = Double(column) * (width + columnGap)
            return (x, width)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id
                && abs(lhs.startMinutes - rhs.startMinutes) < 1e-6
                && abs(lhs.endMinutes - rhs.endMinutes) < 1e-6
                && lhs.column == rhs.column
                && lhs.columnCount == rhs.columnCount
                && lhs.row == rhs.row
                && lhs.rowCount == rhs.rowCount
                && lhs.isWrapped == rhs.isWrapped
                && abs(lhs.y - rhs.y) < 1e-6
                && abs(lhs.height - rhs.height) < 1e-6
        }
    }

    struct DayPlan {
        let allDay: [LAACalendarEvent]
        let timed: [PlacedEvent]
        let scale: LAATodayTimelineScale
        let effectiveColumns: Int
    }

    static let minutesPerDay: Double = LAATodayOverlapPacking.minutesPerDay
    static let minimumVisualMinutes: Double = 32

    /// Splits a day's overlapping events into all-day items and overlap-packed timed blocks
    /// with a piecewise time scale that guarantees readable column widths and minimum block height.
    static func plan(
        events: [LAACalendarEvent],
        for day: Date,
        calendar: Calendar = .current,
        maxColumns: Int = 2,
        canvasWidth: Double? = nil,
        minBlockHeight: Double = LAATodayOverlapPacking.defaultMinBlockHeight,
        minBlockWidth: Double = LAATodayOverlapPacking.defaultMinBlockWidth,
        basePointsPerHour: Double = LAATodayOverlapPacking.defaultBasePointsPerHour,
        columnGap: Double = LAATodayOverlapPacking.defaultColumnGap,
        rowGap: Double = LAATodayOverlapPacking.defaultRowGap,
        blockVerticalInset: Double = LAATodayOverlapPacking.defaultBlockVerticalInset,
        topInset: Double = LAATodayOverlapPacking.defaultTopInset,
        bottomInset: Double = LAATodayOverlapPacking.defaultBottomInset
    ) -> DayPlan {
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
            let empty = LAATodayOverlapPacking.pack(
                items: [],
                maxColumns: maxColumns,
                canvasWidth: canvasWidth,
                minBlockHeight: minBlockHeight,
                minBlockWidth: minBlockWidth,
                basePointsPerHour: basePointsPerHour,
                columnGap: columnGap,
                rowGap: rowGap,
                blockVerticalInset: blockVerticalInset,
                topInset: topInset,
                bottomInset: bottomInset
            )
            return DayPlan(allDay: [], timed: [], scale: empty.scale, effectiveColumns: empty.effectiveColumns)
        }
        let matching = events.filter { $0.overlaps(start: dayStart, end: dayEnd) }
        let allDay = matching.filter(\.allDay)

        var byID: [String: LAACalendarEvent] = [:]
        var overlapItems: [LAATodayOverlapItem] = []
        for event in matching where !event.allDay {
            let clampedStart = event.start < dayStart ? dayStart : event.start
            let clampedEnd = dayEnd < event.end ? dayEnd : event.end
            let startMin = max(0, min(minutesPerDay, clampedStart.timeIntervalSince(dayStart) / 60.0))
            let endMin = max(startMin, min(minutesPerDay, clampedEnd.timeIntervalSince(dayStart) / 60.0))
            byID[event.id] = event
            overlapItems.append(LAATodayOverlapItem(
                id: event.id,
                startMinutes: startMin,
                endMinutes: endMin,
                sortKey: event.title
            ))
        }

        let packed = LAATodayOverlapPacking.pack(
            items: overlapItems,
            maxColumns: maxColumns,
            canvasWidth: canvasWidth,
            minBlockHeight: minBlockHeight,
            minBlockWidth: minBlockWidth,
            basePointsPerHour: basePointsPerHour,
            columnGap: columnGap,
            rowGap: rowGap,
            blockVerticalInset: blockVerticalInset,
            topInset: topInset,
            bottomInset: bottomInset
        )

        let placed: [PlacedEvent] = packed.blocks.compactMap { block in
            guard let event = byID[block.id] else { return nil }
            return PlacedEvent(
                id: block.id,
                event: event,
                startMinutes: block.startMinutes,
                endMinutes: block.endMinutes,
                durationMinutes: block.endMinutes - block.startMinutes,
                column: block.column,
                columnCount: block.columnCount,
                row: block.row,
                rowCount: block.rowCount,
                isWrapped: block.isWrapped,
                y: block.y,
                height: block.height
            )
        }

        return DayPlan(
            allDay: allDay,
            timed: placed,
            scale: packed.scale,
            effectiveColumns: packed.effectiveColumns
        )
    }

    /// Minutes elapsed since local midnight when `day` is the same local day as `now`; otherwise nil.
    static func nowMinutes(now: Date, on day: Date, calendar: Calendar = .current) -> Double? {
        guard calendar.isDate(now, inSameDayAs: day) else { return nil }
        let start = calendar.startOfDay(for: day)
        return max(0, min(minutesPerDay, now.timeIntervalSince(start) / 60.0))
    }

    /// Picks the initial hour to scroll to when opening a day timeline so `now` or the
    /// first event is framed immediately in the viewport.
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

/// Optional DEBUG-only fixed clock (`-laa-today-now HH:mm`) for deterministic screenshot capture.
/// In Release builds this always returns the live clock.
enum LAATodayClock {
    static func now(fallback: Date = Date(), calendar: Calendar = .current) -> Date {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-laa-today-now"), args.indices.contains(index + 1) {
            let parts = args[index + 1].split(separator: ":").compactMap { Int($0) }
            if parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) {
                let start = calendar.startOfDay(for: fallback)
                return start.addingTimeInterval(Double(parts[0] * 3600 + parts[1] * 60))
            }
        }
        #endif
        return fallback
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

/// Resolved SwiftUI colours for one Schedule or Routine timeline block (SPEC.md section C, `timeline-category`).
struct LAATimelineBlockPalette {
    let bar: Color
    let tint: Color
    let recededTint: Color
    let border: Color
}

/// Harmonized timeline colour resolver (SPEC.md section C, DESIGN.md exception `timeline-category`).
/// Keeps Google Calendar hues and Routine slot hues while fixing lightness per mode, compressing
/// chroma, and mixing opaque tints/borders over the active theme set's `surface` role.
enum LAATodayCalendarPalette {
    private static func surfaceRGB(_ palette: LAAPalette) -> LAATimelineRGB {
        LAATimelineRGB(red: palette.raw.surface.red, green: palette.raw.surface.green, blue: palette.raw.surface.blue)
    }

    private static func mutedRGB(_ palette: LAAPalette) -> LAATimelineRGB {
        LAATimelineRGB(red: palette.raw.textMuted.red, green: palette.raw.textMuted.green, blue: palette.raw.textMuted.blue)
    }

    private static func color(_ rgb: LAATimelineRGB) -> Color {
        // laa-design:allow hard-colour timeline-category
        Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }

    private static func fallbackPalette(isDark: Bool) -> LAAPalette {
        LAAPalette(theme: LAAThemeSets.set(id: LAASelectedTheme.shared.themeID), dark: isDark)
    }

    /// Resolves SPEC.md section C bar/tint/receded/border colours for a calendar event.
    static func blockPalette(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar], palette: LAAPalette) -> LAATimelineBlockPalette {
        // laa-design:allow hard-colour calendar-provided-event-colour
        let hex = calendars.first(where: { $0.id == event.calendarId })?.color
        let barRGB = LAATimelineColorMath.harmonise(hexString: hex, isDark: palette.isDark) ?? mutedRGB(palette)
        let resolved = LAATimelineColorMath.resolve(bar: barRGB, surface: surfaceRGB(palette), isDark: palette.isDark)
        return LAATimelineBlockPalette(
            bar: color(resolved.bar),
            tint: color(resolved.tint),
            recededTint: color(resolved.recededTint),
            border: color(resolved.border)
        )
    }

    /// Resolves SPEC.md section C bar/tint/receded/border colours for a Routine `period`.
    static func routinePalette(for period: String, palette: LAAPalette) -> LAATimelineBlockPalette {
        let slot = LAARoutineCategorySlot.slot(for: period)
        let resolved = slot.resolve(surface: surfaceRGB(palette), isDark: palette.isDark)
        return LAATimelineBlockPalette(
            bar: color(resolved.bar),
            tint: color(resolved.tint),
            recededTint: color(resolved.recededTint),
            border: color(resolved.border)
        )
    }

    /// Harmonized bar accent for Week / Month / Agenda rows.
    static func accent(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar], colorScheme: ColorScheme = .light) -> Color {
        blockPalette(for: event, in: calendars, palette: fallbackPalette(isDark: colorScheme == .dark)).bar
    }

    static func cardTint(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar],
                         colorScheme: ColorScheme) -> Color {
        blockPalette(for: event, in: calendars, palette: fallbackPalette(isDark: colorScheme == .dark)).tint
    }

    static func cardBorder(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar],
                           colorScheme: ColorScheme) -> Color {
        blockPalette(for: event, in: calendars, palette: fallbackPalette(isDark: colorScheme == .dark)).border
    }

    static func calendarName(for event: LAACalendarEvent, in calendars: [LAAGoogleCalendar]) -> String? {
        guard let title = calendars.first(where: { $0.id == event.calendarId })?.title
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }
}
#endif
