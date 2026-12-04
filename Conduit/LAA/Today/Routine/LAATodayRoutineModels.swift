#if LAA_BUILD
import Foundation

// MARK: - Custom Routine Models synced with Alstroemeria (`hq/owner/habits.yaml`, fup_454d2876fd52)

enum LAAOwnerRoutineStatus: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case adopted
    case draft
    case paused

    var id: String { rawValue }

    var jaTitle: String {
        switch self {
        case .adopted: "採用済み"
        case .draft: "草案"
        case .paused: "一時停止"
        }
    }
}

struct LAAOwnerRoutineRest: Codable, Hashable, Sendable {
    let fromHabitId: String
    let toHabitId: String
}

struct LAAOwnerRoutineItem: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let period: String
    let time: String?
    let name: String
    let action: String
    let firstStep: String?
    let goalId: String?
    let status: String

    var parsedStatus: LAAOwnerRoutineStatus {
        LAAOwnerRoutineStatus(rawValue: status) ?? .adopted
    }

    var isTimed: Bool {
        guard let time else { return false }
        return !time.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct LAAOwnerRoutineProgress: Codable, Equatable, Sendable {
    let done: Int
    let total: Int
}

struct LAAOwnerRoutineListResponse: Decodable, Sendable {
    let date: String
    let scheduleLabel: String?
    let rest: LAAOwnerRoutineRest?
    let items: [LAAOwnerRoutineItem]
    let checkedIds: [String]
    let progress: LAAOwnerRoutineProgress
}

struct LAAOwnerRoutineCreatePayload: Encodable, Sendable {
    let period: String
    let time: String?
    let name: String
    let action: String
    let firstStep: String?
    let goalId: String?
    let status: String
}

struct LAAOwnerRoutinePatchPayload: Encodable, Sendable {
    var period: String?
    var time: String?
    var name: String?
    var action: String?
    var firstStep: String?
    var goalId: String?
    var status: String?
}

struct LAAOwnerRoutineOrderPayload: Encodable, Sendable {
    var ids: [String]?
    var scheduleLabel: String?
}

struct LAAOwnerRoutineCheckPayload: Encodable, Sendable {
    let done: Bool
}

struct LAAOwnerRoutineDeleteResponse: Decodable, Sendable {
    let id: String
    let deleted: Bool
}

// MARK: - Grouping & Date Engine

struct LAAOwnerRoutineGroup: Identifiable, Equatable, Sendable {
    let period: String
    let items: [LAAOwnerRoutineItem]
    var id: String { period }
}

enum LAATodayRoutineFilter: String, CaseIterable, Identifiable, Sendable {
    case active
    case timed
    case all

    var id: String { rawValue }

    var jaTitle: String {
        switch self {
        case .active: "稼働中"
        case .timed: "時刻あり"
        case .all: "すべて"
        }
    }
}

enum LAATodayRoutineEngine {
    static let presetPeriods: [String] = [
        "起床後", "午前", "昼", "午後", "夜", "就寝前", "平日", "週3回", "日曜", "月末",
    ]

    static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        return cal
    }

    static func isoDate(_ date: Date, cal: Calendar = calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 2026, c.month ?? 1, c.day ?? 1)
    }

    static func parseISODate(_ text: String, cal: Calendar = calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var comps = DateComponents()
        comps.calendar = cal
        comps.timeZone = cal.timeZone
        comps.year = parts[0]
        comps.month = parts[1]
        comps.day = parts[2]
        comps.hour = 12
        return cal.date(from: comps)
    }

    static func shiftISODate(_ text: String, byDays delta: Int, cal: Calendar = calendar) -> String {
        guard let date = parseISODate(text, cal: cal),
              let next = cal.date(byAdding: .day, value: delta, to: date) else {
            return text
        }
        return isoDate(next, cal: cal)
    }

    static func displayDateLabel(_ iso: String, todayISO: String, cal: Calendar = calendar) -> String {
        guard let date = parseISODate(iso, cal: cal) else { return iso }
        let c = cal.dateComponents([.month, .day, .weekday], from: date)
        let weekdays = ["日", "月", "火", "水", "木", "金", "土"]
        let wd = weekdays[max(0, min(6, (c.weekday ?? 1) - 1))]
        let base = "\(c.month ?? 1)月\(c.day ?? 1)日 \(wd)曜"
        return iso == todayISO ? "\(base)・今日" : base
    }

    static func filtered(_ items: [LAAOwnerRoutineItem], by filter: LAATodayRoutineFilter) -> [LAAOwnerRoutineItem] {
        switch filter {
        case .active:
            return items.filter { $0.parsedStatus != .paused }
        case .timed:
            return items.filter { $0.parsedStatus != .paused && $0.isTimed }
        case .all:
            return items
        }
    }

    /// Groups items by `period` preserving canonical daily chronological order first,
    /// followed by any custom user-defined periods in order of first appearance.
    static func grouped(_ items: [LAAOwnerRoutineItem]) -> [LAAOwnerRoutineGroup] {
        var order: [String] = []
        var buckets: [String: [LAAOwnerRoutineItem]] = [:]
        for item in items {
            if buckets[item.period] == nil {
                order.append(item.period)
            }
            buckets[item.period, default: []].append(item)
        }
        let rank: [String: Int] = Dictionary(uniqueKeysWithValues: presetPeriods.enumerated().map { ($1, $0) })
        let sortedPeriods = order.sorted { lhs, rhs in
            let lr = rank[lhs] ?? Int.max
            let rr = rank[rhs] ?? Int.max
            if lr != rr { return lr < rr }
            let li = order.firstIndex(of: lhs) ?? 0
            let ri = order.firstIndex(of: rhs) ?? 0
            return li < ri
        }
        return sortedPeriods.compactMap { period in
            guard let list = buckets[period], !list.isEmpty else { return nil }
            return LAAOwnerRoutineGroup(period: period, items: list)
        }
    }

    static func progress(items: [LAAOwnerRoutineItem], checkedIDs: Set<String>) -> LAAOwnerRoutineProgress {
        let active = items.filter { $0.parsedStatus != .paused }
        let done = active.filter { checkedIDs.contains($0.id) }.count
        return LAAOwnerRoutineProgress(done: done, total: active.count)
    }

    static func formatTime(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", max(0, min(23, hour)), max(0, min(59, minute)))
    }

    static func parseTime(_ text: String?) -> (hour: Int, minute: Int)? {
        guard let text else { return nil }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }
}
#endif
