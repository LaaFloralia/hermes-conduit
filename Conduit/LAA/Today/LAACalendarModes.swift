#if LAA_BUILD
import Foundation

struct LAAGoogleCalendar: Codable, Identifiable {
    let id: String; let title: String; let color: String
    let selected: Bool; let writable: Bool
}
struct LAAGoogleCalendarList: Decodable { let items: [LAAGoogleCalendar] }
struct LAACalendarLocalState: Codable {
    let calendars: [LAAGoogleCalendar]; let selectedIDs: [String]; let events: [LAACalendarEvent]
    var skippedCount: Int? = nil
}
enum LAACalendarDates {
    static func allDayRange(start: Date, end: Date, calendar: Calendar = .current) -> DateInterval {
        let first = calendar.startOfDay(for: start)
        let proposed = calendar.startOfDay(for: end)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: first) ?? first.addingTimeInterval(86_400)
        return DateInterval(start: first, end: proposed > first ? proposed : nextDay)
    }
}

/// Calendar visualization modes inside Today › 予定.
/// Matches CollectUI's `D / W / M / Y` switcher plus the Agenda list toggle.
/// Legacy `.habits` was removed with the standalone Habit tab (2026-12-04).
enum LAACalendarMode: String, CaseIterable, Identifiable {
    case day, week, month, year, list

    var id: String { rawValue }

    /// The four calendar layout modes shown in the CollectUI floating `D / W / M / Y` capsule.
    static let calendarModes: [Self] = [.day, .week, .month, .year]

    /// Visible modes in the primary switcher (no legacy `.habits`).
    static let visibleModes: [Self] = calendarModes

    /// Single-letter labels for the compact CollectUI floating mode dock.
    var shortLabel: String {
        switch self {
        case .day: return String("D")
        case .week: return String("W")
        case .month: return String("M")
        case .year: return String("Y")
        case .list: return String("A")
        }
    }

    /// Short English names for VoiceOver, tooltips, and accessibility.
    var title: String {
        switch self {
        case .day: return String("Day")
        case .week: return String("Week")
        case .month: return String("Month")
        case .year: return String("Year")
        case .list: return String("Agenda")
        }
    }

    static func agendaDays(events: [LAACalendarEvent], now: Date, calendar: Calendar = .current) -> [Date] {
        let today = calendar.startOfDay(for: now)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }.filter { day in
            if day == today { return true }
            let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            return events.contains { $0.overlaps(start: day, end: end) }
        }
    }

    /// Returns the 7 local days (start of day) of the week containing `date`.
    static func weekDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: date) else {
            return [calendar.startOfDay(for: date)]
        }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
    }

    /// Returns the 42 local days (6 weeks) of the month grid containing `date`.
    static func monthGridDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        let interval = Self.month.range(containing: date, calendar: calendar)
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
    }

    /// Logical local-day span represented by this mode (always <= 42 days).
    func range(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        let day = calendar.startOfDay(for: date)
        let fallbackDayEnd = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        let fallbackWeek = DateInterval(start: day, end: calendar.date(byAdding: .day, value: 7, to: day) ?? day.addingTimeInterval(86_400 * 7))
        switch self {
        case .day:
            return DateInterval(start: day, end: fallbackDayEnd)
        case .week:
            return calendar.dateInterval(of: .weekOfYear, for: date) ?? fallbackWeek
        case .month, .year:
            let monthStart = calendar.dateInterval(of: .month, for: date)?.start ?? day
            let start = calendar.dateInterval(of: .weekOfYear, for: monthStart)?.start ?? monthStart
            let end = calendar.date(byAdding: .day, value: 42, to: start) ?? start.addingTimeInterval(86_400 * 42)
            return DateInterval(start: start, end: end)
        case .list:
            return fallbackWeek
        }
    }

    /// Bridge query span for this mode (always <= 42 days).
    /// Day mode fetches its full 7-day week so the Week Strip renders event dots
    /// across all 7 days and tapping sibling days is instant.
    func fetchRange(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        let day = calendar.startOfDay(for: date)
        let fallbackWeek = DateInterval(start: day, end: calendar.date(byAdding: .day, value: 7, to: day) ?? day.addingTimeInterval(86_400 * 7))
        switch self {
        case .day, .week:
            return calendar.dateInterval(of: .weekOfYear, for: date) ?? fallbackWeek
        case .month, .year:
            return range(containing: date, calendar: calendar)
        case .list:
            let week = calendar.dateInterval(of: .weekOfYear, for: date) ?? fallbackWeek
            let agenda = range(containing: date, calendar: calendar)
            let start = min(week.start, agenda.start)
            let end = max(week.end, agenda.end)
            return DateInterval(start: start, end: end)
        }
    }

    /// Steps `date` forward or backward by one period for this mode.
    func step(_ date: Date, by direction: Int, calendar: Calendar = .current) -> Date {
        switch self {
        case .day, .week, .list:
            return calendar.date(byAdding: .day, value: direction * 7, to: date) ?? date
        case .month:
            return calendar.date(byAdding: .month, value: direction, to: date) ?? date
        case .year:
            return calendar.date(byAdding: .year, value: direction, to: date) ?? date
        }
    }

    #if DEBUG
    static var launched: LAACalendarMode? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-laa-today-mode"),
              arguments.indices.contains(index + 1) else { return nil }
        return LAACalendarMode(rawValue: arguments[index + 1])
    }
    #endif
}
#endif
