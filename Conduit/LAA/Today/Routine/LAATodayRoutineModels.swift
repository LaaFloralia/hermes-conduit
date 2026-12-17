#if LAA_BUILD
import Foundation

// MARK: - Tag-Based Fixed Routine Models (fup_9c805b96bd0e, fup_25551c3e4e4e)

enum LAAOwnerRoutineStatus: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case adopted
    case draft
    case paused

    var id: String { rawValue }

    var title: String {
        switch self {
        case .adopted: LAACopy.Today.adopted
        case .draft: LAACopy.Today.draft
        case .paused: LAACopy.Today.paused
        }
    }

    var jaTitle: String { title }
}

struct LAAOwnerRoutineTag: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let builtIn: Bool
    let itemCount: Int

    static let weekdayID = "weekday"
    static let defaultTags: [LAAOwnerRoutineTag] = [
        LAAOwnerRoutineTag(id: "weekday", name: "平日", builtIn: true, itemCount: 0),
        LAAOwnerRoutineTag(id: "holiday", name: "休日", builtIn: true, itemCount: 0),
        LAAOwnerRoutineTag(id: "public-holiday", name: "祝日", builtIn: true, itemCount: 0),
    ]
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
    let durationMinutes: Int?

    init(
        id: String,
        period: String,
        time: String?,
        name: String,
        action: String,
        firstStep: String?,
        goalId: String?,
        status: String,
        durationMinutes: Int? = nil
    ) {
        self.id = id
        self.period = period
        self.time = time
        self.name = name
        self.action = action
        self.firstStep = firstStep
        self.goalId = goalId
        self.status = status
        self.durationMinutes = durationMinutes
    }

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
    let activeTagId: String?
    let tags: [LAAOwnerRoutineTag]?
    let scheduleLabel: String?
    let rest: LAAOwnerRoutineRest?
    let items: [LAAOwnerRoutineItem]
    let checkedIds: [String]
    let progress: LAAOwnerRoutineProgress
}

struct LAAOwnerRoutineTagCreatePayload: Encodable, Sendable {
    let name: String
    let copyFromTagId: String?
}

struct LAAOwnerRoutineTagPatchPayload: Encodable, Sendable {
    let name: String
}

struct LAAOwnerRoutineCreatePayload: Encodable, Sendable {
    let period: String
    let time: String?
    let name: String
    let action: String
    let firstStep: String?
    let goalId: String?
    let status: String
    let durationMinutes: Int?
    let tagId: String?

    init(
        period: String,
        time: String?,
        name: String,
        action: String,
        firstStep: String?,
        goalId: String?,
        status: String,
        durationMinutes: Int? = nil,
        tagId: String? = nil
    ) {
        self.period = period
        self.time = time
        self.name = name
        self.action = action
        self.firstStep = firstStep
        self.goalId = goalId
        self.status = status
        self.durationMinutes = durationMinutes
        self.tagId = tagId
    }
}

struct LAAOwnerRoutineTagSnapshot: Codable, Equatable, Sendable {
    let items: [LAAOwnerRoutineItem]
    let scheduleLabel: String
    let rest: LAAOwnerRoutineRest?
    let checkedDate: String
    let checkedIDs: [String]
}

struct LAAOwnerRoutineLocalState: Codable, Sendable {
    let activeTagID: String
    let tags: [LAAOwnerRoutineTag]
    let snapshotsByTag: [String: LAAOwnerRoutineTagSnapshot]
}

struct LAAOwnerRoutinePatchPayload: Encodable, Sendable {
    var period: String?
    var time: String?
    var name: String?
    var action: String?
    var firstStep: String?
    var goalId: String?
    var status: String?
    var durationMinutes: Int?
    var clearDurationMinutes: Bool = false
    var tagId: String?

    private enum CodingKeys: String, CodingKey {
        case period, time, name, action, firstStep, goalId, status, durationMinutes, tagId
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(period, forKey: .period)
        try container.encodeIfPresent(time, forKey: .time)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(action, forKey: .action)
        try container.encodeIfPresent(firstStep, forKey: .firstStep)
        try container.encodeIfPresent(goalId, forKey: .goalId)
        try container.encodeIfPresent(status, forKey: .status)
        if clearDurationMinutes {
            try container.encodeNil(forKey: .durationMinutes)
        } else {
            try container.encodeIfPresent(durationMinutes, forKey: .durationMinutes)
        }
        try container.encodeIfPresent(tagId, forKey: .tagId)
    }
}

struct LAAOwnerRoutineOrderPayload: Encodable, Sendable {
    var ids: [String]?
    var scheduleLabel: String?
    var tagId: String?
}

struct LAAOwnerRoutineCheckPayload: Encodable, Sendable {
    let done: Bool
    let tagId: String?

    init(done: Bool, tagId: String? = nil) {
        self.done = done
        self.tagId = tagId
    }
}

struct LAAOwnerRoutineDeleteResponse: Decodable, Sendable {
    let id: String
    let deleted: Bool
}

// MARK: - Grouping, Tag & Schedule-'D' Timeline Engine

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

    var title: String {
        switch self {
        case .active: LAACopy.Today.active
        case .timed: LAACopy.Today.timed
        case .all: LAACopy.Today.all
        }
    }

    var jaTitle: String { title }
}

struct LAATodayRoutinePlacedBlock: Identifiable, Equatable, Sendable {
    let id: String
    let item: LAAOwnerRoutineItem
    /// Minutes from 00:00 (`0..<1440`).
    let startMinutes: Double
    /// Logical end minutes from 00:00 (`startMinutes...1440`).
    let endMinutes: Double
    /// Actual logical duration in minutes (used for time range label).
    let actualDurationMinutes: Int
    /// Visual duration in minutes (matches logical duration; visual stretching lives in the time scale).
    let visualDurationMinutes: Double
    let column: Int
    let columnCount: Int
    let row: Int
    let rowCount: Int
    let isWrapped: Bool
    let y: Double
    let height: Double
    let categorySlot: LAARoutineCategorySlot

    /// Compact tabular time range per SPEC.md (`08:30–11:00`, en dash, no spaces).
    var timeRangeLabel: String {
        let start = Int(startMinutes.rounded())
        let end = min(24 * 60, start + actualDurationMinutes)
        return "\(LAATodayRoutineEngine.formatMinutes(start))–\(LAATodayRoutineEngine.formatMinutes(end))"
    }

    func horizontalFrame(canvasWidth: Double, columnGap: Double = LAATodayOverlapPacking.defaultColumnGap) -> (x: Double, width: Double) {
        let cols = max(1, columnCount)
        let width = max(0, (canvasWidth - columnGap * Double(cols - 1)) / Double(cols))
        let x = Double(column) * (width + columnGap)
        return (x, width)
    }
}

struct LAATodayRoutineTimelinePlan: Equatable, Sendable {
    let flexible: [LAAOwnerRoutineItem]
    let timed: [LAATodayRoutinePlacedBlock]
    let scale: LAATodayTimelineScale
    let effectiveColumns: Int
}

enum LAATodayRoutineEngine {
    static let presetPeriods: [String] = [
        "起床後", "午前", "昼", "午後", "夜", "就寝前", "平日", "週3回", "日曜", "月末",
    ]

    static let durationChoices: [Int] = [15, 20, 30, 45, 60, 90, 120, 180]
    static let defaultBlockDurationMinutes = 30

    static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        return cal
    }()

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

    static func formatMinutes(_ totalMinutes: Int) -> String {
        let clamped = max(0, min(24 * 60, totalMinutes))
        if clamped == 24 * 60 { return "24:00" }
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    static func parseTime(_ text: String?) -> (hour: Int, minute: Int)? {
        guard let text else { return nil }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    /// Minutes elapsed since local midnight for the live `Now` indicator on the Routine timeline.
    static func nowMinutes(now: Date = Date(), calendar: Calendar = .current) -> Double {
        let start = calendar.startOfDay(for: now)
        return max(0, min(LAATodayTimelineLayout.minutesPerDay, now.timeIntervalSince(start) / 60.0))
    }

    /// Plans a tag's fixed routines onto the shared SPEC.md section D overlap-packed timeline geometry.
    static func timelinePlan(
        items: [LAAOwnerRoutineItem],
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
    ) -> LAATodayRoutineTimelinePlan {
        var flexible: [LAAOwnerRoutineItem] = []
        var parsedTimed: [(item: LAAOwnerRoutineItem, startMin: Int)] = []

        for item in items {
            if let parsed = parseTime(item.time) {
                parsedTimed.append((item, parsed.hour * 60 + parsed.minute))
            } else {
                flexible.append(item)
            }
        }

        parsedTimed.sort { lhs, rhs in
            if lhs.startMin != rhs.startMin { return lhs.startMin < rhs.startMin }
            return lhs.item.id < rhs.item.id
        }

        let dayMax = LAATodayOverlapPacking.minutesPerDay

        var metaByID: [String: (item: LAAOwnerRoutineItem, actualDuration: Int)] = [:]
        var overlapItems: [LAATodayOverlapItem] = []
        overlapItems.reserveCapacity(parsedTimed.count)

        for (idx, entry) in parsedTimed.enumerated() {
            let nextStart = idx + 1 < parsedTimed.count ? parsedTimed[idx + 1].startMin : nil
            let inferredDuration: Int
            if let explicit = entry.item.durationMinutes, explicit >= 5 {
                inferredDuration = explicit
            } else if let next = nextStart, next > entry.startMin {
                let gap = next - entry.startMin
                inferredDuration = max(15, min(60, gap))
            } else {
                inferredDuration = defaultBlockDurationMinutes
            }
            let startDouble = max(0, min(dayMax, Double(entry.startMin)))
            let endDouble = min(dayMax, startDouble + Double(inferredDuration))
            metaByID[entry.item.id] = (entry.item, inferredDuration)
            overlapItems.append(LAATodayOverlapItem(
                id: entry.item.id,
                startMinutes: startDouble,
                endMinutes: endDouble,
                sortKey: entry.item.name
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

        let placed: [LAATodayRoutinePlacedBlock] = packed.blocks.compactMap { block in
            guard let meta = metaByID[block.id] else { return nil }
            return LAATodayRoutinePlacedBlock(
                id: block.id,
                item: meta.item,
                startMinutes: block.startMinutes,
                endMinutes: block.endMinutes,
                actualDurationMinutes: meta.actualDuration,
                visualDurationMinutes: block.endMinutes - block.startMinutes,
                column: block.column,
                columnCount: block.columnCount,
                row: block.row,
                rowCount: block.rowCount,
                isWrapped: block.isWrapped,
                y: block.y,
                height: block.height,
                categorySlot: LAARoutineCategorySlot.slot(for: meta.item.period)
            )
        }

        return LAATodayRoutineTimelinePlan(
            flexible: flexible,
            timed: placed,
            scale: packed.scale,
            effectiveColumns: packed.effectiveColumns
        )
    }

    /// Frames the `Now` indicator immediately in the Routine timeline viewport (matching Schedule `D`).
    static func defaultScrollHour(items: [LAAOwnerRoutineItem], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let plan = timelinePlan(items: items)
        let nowHour = Int(nowMinutes(now: now, calendar: calendar) / 60.0)
        if nowHour < 6, let first = plan.timed.first, first.startMinutes >= 6 * 60 {
            return max(0, min(19, Int(first.startMinutes / 60.0) - 1))
        }
        return max(0, min(19, nowHour - 1))
    }
}
#endif
