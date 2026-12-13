#if LAA_BUILD
import Foundation

/// Values are already bucketed by the receipt's Japan date, never the device's time zone.
struct LAATokenHistory: Decodable {
    enum Interval: String, CaseIterable, Identifiable {
        case week = "Weekly", month = "Monthly", year = "Yearly"
        var id: String { rawValue }

        func label(_ start: String) -> String {
            let date = start.replacingOccurrences(of: "-", with: "/")
            switch self {
            case .week: return date + " 〜"
            case .month: return String(date.prefix(7))
            case .year: return String(date.prefix(4))
            }
        }
    }

    struct Intervals<T: Decodable>: Decodable {
        let week, month, year: T
        subscript(unit: Interval) -> T {
            switch unit {
            case .week: week
            case .month: month
            case .year: year
            }
        }
    }

    struct Amount: Decodable {
        let total: Int64
        let input, output, totalOnly: Int64?
        let cacheRead, cacheWrite, reasoning: Int64?
        let display, first: String
        var from: String { first.replacingOccurrences(of: "-", with: "/") + " 〜" }
        var number: String { display.replacingOccurrences(of: "トークン", with: "") }
        var exact: String { total.formatted(.number.locale(Locale(identifier: "ja_JP"))) + "トークン" }
    }

    struct Provider: Decodable, Identifiable {
        let id: String
        let usage: Amount?
        var name: String {
            switch id {
            case "claude": "Claude"
            case "gpt": "GPT"
            case "googlePro": "Google AI Pro"
            case "googleUltra": "Google AI Ultra"
            default: id
            }
        }
    }

    struct Period: Decodable, Identifiable {
        let start: String
        let total: Amount
        let providers: [Provider]
        var id: String { start }
    }

    let status: String
    let total: Amount?
    let providers: [Provider]?
    let periods: Intervals<[Period]>?
    let unplaced: Intervals<Int64>?
    let asOf: Int64?
    let coverage: [String]?
    let stale: Bool?

    var timestamp: String? {
        guard let asOf else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
        formatter.dateFormat = "yyyy/MM/dd HH:mm 'JST'"
        return formatter.string(from: Date(timeIntervalSince1970: Double(asOf)))
    }
}
#endif
