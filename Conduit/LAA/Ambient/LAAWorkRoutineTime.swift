#if LAA_BUILD
import Foundation

/// Next delivery time for the Mac staff panel, separate from Work navigation.
enum LAAWorkRoutineTime {
    /// Built once: a formatter per call cost the Mac's staff panel most of
    /// its redraw, two of them inside every comparison of its routine sort
    /// (sampled on 2612070456, 2026-12-07). Parsing is thread-safe.
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let date = fractional.date(from: text) { return date }
        return plain.date(from: text)
    }

    /// "今日 09:00", "明日 09:00", "11/4 09:00" or "時刻未確認".
    static func next(_ text: String?, now: Date = Date()) -> String {
        guard let date = date(text) else { return "時刻未確認" }
        return next(date, now: now)
    }

    static func next(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.autoupdatingCurrent
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let clock = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        guard !calendar.isDate(date, inSameDayAs: now) else { return "今日 " + clock }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "明日 " + clock }
        let day = calendar.dateComponents([.month, .day], from: date)
        return "\(day.month ?? 0)/\(day.day ?? 0) " + clock
    }
}
#endif
