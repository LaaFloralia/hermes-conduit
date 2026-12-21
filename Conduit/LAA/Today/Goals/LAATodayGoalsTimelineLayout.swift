#if LAA_BUILD
import Foundation

// MARK: - Today › Goals Timeline Pure Layout (SPEC.md section E)
//
// Foundation-only pure layout engine for the Goals chronological timeline.
// All date math uses integer civil day numbers derived from strict YYYY-MM-DD
// strings; Foundation `Date` is never used or compared here.

enum LAATodayGoalsTimelineBand: String, CaseIterable, Hashable, Sendable {
    case short
    case mid
    case long
}

enum LAATodayGoalsTimelineStatus: String, Hashable, Sendable {
    case adopted
    case draft
    case paused
    case completed
}

struct LAATodayGoalsTimelineMilestoneInput: Equatable, Sendable {
    let id: String
    let title: String
    let targetDate: String?
    let done: Bool

    init(id: String, title: String = "", targetDate: String? = nil, done: Bool = false) {
        self.id = id
        self.title = title
        self.targetDate = targetDate
        self.done = done
    }
}

struct LAATodayGoalsTimelineGoalInput: Equatable, Sendable {
    let id: String
    let title: String
    let targetDate: String?
    let status: LAATodayGoalsTimelineStatus
    let horizon: LAATodayGoalsTimelineBand?
    let explicitHorizon: Bool
    let milestones: [LAATodayGoalsTimelineMilestoneInput]

    init(
        id: String,
        title: String = "",
        targetDate: String? = nil,
        status: LAATodayGoalsTimelineStatus = .adopted,
        horizon: LAATodayGoalsTimelineBand? = nil,
        explicitHorizon: Bool = false,
        milestones: [LAATodayGoalsTimelineMilestoneInput] = []
    ) {
        self.id = id
        self.title = title
        self.targetDate = targetDate
        self.status = status
        self.horizon = horizon
        self.explicitHorizon = explicitHorizon
        self.milestones = milestones
    }
}

enum LAATodayGoalsTimelineLayout {
    struct CivilDate: Equatable, Hashable, Sendable {
        let year: Int
        let month: Int
        let day: Int
        let dayNumber: Int

        var isoString: String {
            LAATodayGoalsTimelineLayout.formatISO(year: year, month: month, day: day)
        }

        var monthDayLabel: String {
            LAATodayGoalsTimelineLayout.formatMonthDay(month: month, day: day)
        }

        func monthDayLabel(locale: Locale?) -> String {
            LAATodayGoalsTimelineLayout.formatMonthDay(month: month, day: day, locale: locale)
        }
    }

    struct Metrics: Equatable, Sendable {
        let overdueHeaderHeight: Double
        let nowRowHeight: Double
        let bandHeaderHeight: Double
        let tickHeight: Double
        let goalPaddingVertical: Double
        let goalTitleHeight: Double
        let milestoneMeterGap: Double
        let milestoneMeterHeight: Double
        let nextLineGap: Double
        let nextLineHeight: Double
        let showsNextMilestoneLine: Bool

        static let phone = Metrics(
            overdueHeaderHeight: 28,
            nowRowHeight: 28,
            bandHeaderHeight: 28,
            tickHeight: 20,
            goalPaddingVertical: 12,
            goalTitleHeight: 22,
            milestoneMeterGap: 8,
            milestoneMeterHeight: 6,
            nextLineGap: 8,
            nextLineHeight: 16,
            showsNextMilestoneLine: true
        )

        static let mac = Metrics(
            overdueHeaderHeight: 28,
            nowRowHeight: 28,
            bandHeaderHeight: 28,
            tickHeight: 20,
            goalPaddingVertical: 12,
            goalTitleHeight: 20,
            milestoneMeterGap: 8,
            milestoneMeterHeight: 6,
            nextLineGap: 8,
            nextLineHeight: 16,
            showsNextMilestoneLine: false
        )

        func goalRowHeight(hasMilestones: Bool, hasNextMilestone: Bool) -> Double {
            var total = goalPaddingVertical * 2 + goalTitleHeight
            if hasMilestones {
                total += milestoneMeterGap + milestoneMeterHeight
            }
            if showsNextMilestoneLine && hasNextMilestone {
                total += nextLineGap + nextLineHeight
            }
            return total
        }
    }

    enum MilestoneNodeState: Equatable, Sendable {
        case done
        case open
        case overdue
    }

    struct MilestoneNode: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let targetDate: String?
        let shortDateLabel: String?
        let state: MilestoneNodeState
        /// Position along the goal's milestone meter in `(0, 1]`.
        let fraction: Double
    }

    struct NextMilestone: Equatable, Sendable {
        let id: String
        let title: String
        let targetDate: String?
        let shortDateLabel: String?
        let isOverdue: Bool
    }

    struct GoalRow: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let targetDate: String?
        let targetDay: Int?
        let shortDateLabel: String?
        let status: LAATodayGoalsTimelineStatus
        /// Nil for Overdue, Anytime, and Done rows; `.short`/`.mid`/`.long` on the axis.
        let band: LAATodayGoalsTimelineBand?
        /// Shown only when the goal's explicit horizon differs from its date-derived band.
        let explicitHorizonTag: LAATodayGoalsTimelineBand?
        let isOverdue: Bool
        let doneCount: Int
        let totalCount: Int
        let progressFraction: Double
        let milestoneNodes: [MilestoneNode]
        let nextMilestone: NextMilestone?
        /// Vertical position on the axis (0 for non-axis Anytime / Done rows).
        let y: Double
        let height: Double
        /// True when directly preceded by another goal entry in the same zone.
        let showsTopRule: Bool

        var maxY: Double { y + height }
    }

    struct TickRow: Identifiable, Equatable, Sendable {
        let id: String
        let band: LAATodayGoalsTimelineBand
        let label: String
        let startDay: Int
        let endDay: Int
        let y: Double
        let height: Double

        var maxY: Double { y + height }
    }

    enum AxisRow: Identifiable, Equatable, Sendable {
        case overdueHeader(y: Double, height: Double)
        case nowMarker(dateLabel: String, dayNumber: Int, y: Double, height: Double)
        case bandHeader(band: LAATodayGoalsTimelineBand, y: Double, height: Double)
        case tick(TickRow)
        case goal(GoalRow)

        var id: String {
            switch self {
            case .overdueHeader: return "axis.overdue.header"
            case .nowMarker: return "axis.now"
            case .bandHeader(let band, _, _): return "axis.band.\(band.rawValue)"
            case .tick(let row): return row.id
            case .goal(let row): return "axis.goal.\(row.id)"
            }
        }

        var y: Double {
            switch self {
            case .overdueHeader(let y, _): return y
            case .nowMarker(_, _, let y, _): return y
            case .bandHeader(_, let y, _): return y
            case .tick(let row): return row.y
            case .goal(let row): return row.y
            }
        }

        var height: Double {
            switch self {
            case .overdueHeader(_, let h): return h
            case .nowMarker(_, _, _, let h): return h
            case .bandHeader(_, _, let h): return h
            case .tick(let row): return row.height
            case .goal(let row): return row.height
            }
        }

        var maxY: Double { y + height }
    }

    struct BandSection: Identifiable, Equatable, Sendable {
        let band: LAATodayGoalsTimelineBand
        let headerY: Double
        let minY: Double
        let maxY: Double
        let rows: [AxisRow]
        let goalCount: Int

        var id: String { band.rawValue }
    }

    struct BandRange: Equatable, Sendable {
        let band: LAATodayGoalsTimelineBand
        let minY: Double
        let maxY: Double
        let goalCount: Int
    }

    struct Result: Equatable, Sendable {
        let todayISO: String
        let todayLabel: String
        let todayDay: Int
        let overdue: [GoalRow]
        let anytime: [GoalRow]
        let done: [GoalRow]
        let axisRows: [AxisRow]
        let bands: [BandSection]
        let bandRanges: [BandRange]
        let ticks: [TickRow]
        let totalAxisHeight: Double

        var orderedGoalIDs: [String] {
            var ids: [String] = []
            ids.reserveCapacity(overdue.count + anytime.count + done.count + bands.reduce(0) { $0 + $1.goalCount })
            for row in overdue { ids.append(row.id) }
            for section in bands {
                for item in section.rows {
                    if case .goal(let row) = item { ids.append(row.id) }
                }
            }
            for row in anytime { ids.append(row.id) }
            for row in done { ids.append(row.id) }
            return ids
        }

        var hasAxisGoals: Bool {
            !overdue.isEmpty || bands.contains { $0.goalCount > 0 }
        }
    }

    // MARK: - Pure Civil Date Math (Proleptic Gregorian, Integer Day Numbers)

    private static let monthAbbreviations = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    /// Howard Hinnant's proleptic Gregorian civil-to-days algorithm (days since 1970-01-01).
    static func daysFromCivil(year y0: Int, month m: Int, day d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Strict parser for `YYYY-MM-DD`. Rejects non-ISO shapes and non-existent dates (e.g. 2027-02-29).
    static func parseISODate(_ raw: String?) -> CivilDate? {
        guard let raw else { return nil }
        let bytes = Array(raw.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }

        func digit(_ byte: UInt8) -> Int? {
            guard byte >= 48 && byte <= 57 else { return nil }
            return Int(byte - 48)
        }

        guard let y0 = digit(bytes[0]), let y1 = digit(bytes[1]),
              let y2 = digit(bytes[2]), let y3 = digit(bytes[3]),
              let m0 = digit(bytes[5]), let m1 = digit(bytes[6]),
              let d0 = digit(bytes[8]), let d1 = digit(bytes[9]) else {
            return nil
        }

        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1

        guard year >= 1 && year <= 9999,
              month >= 1 && month <= 12 else {
            return nil
        }
        let maxDay = daysInMonth(year: year, month: month)
        guard day >= 1 && day <= maxDay else { return nil }

        let dayNumber = daysFromCivil(year: year, month: month, day: day)
        return CivilDate(year: year, month: month, day: day, dayNumber: dayNumber)
    }

    /// Adds `months` calendar months, clamping the day to the target month's last day
    /// (matches Bridge `addMonthsIso` / `deriveHorizon`).
    static func addMonths(_ date: CivilDate, months: Int) -> CivilDate {
        let total = date.year * 12 + (date.month - 1) + months
        let targetYear = floorDiv(total, 12)
        let targetMonth = floorMod(total, 12) + 1
        let clampedDay = min(date.day, daysInMonth(year: targetYear, month: targetMonth))
        let dayNumber = daysFromCivil(year: targetYear, month: targetMonth, day: clampedDay)
        return CivilDate(year: targetYear, month: targetMonth, day: clampedDay, dayNumber: dayNumber)
    }

    static func monthStart(year: Int, month: Int) -> CivilDate {
        let total = year * 12 + (month - 1)
        let targetYear = floorDiv(total, 12)
        let targetMonth = floorMod(total, 12) + 1
        let dayNumber = daysFromCivil(year: targetYear, month: targetMonth, day: 1)
        return CivilDate(year: targetYear, month: targetMonth, day: 1, dayNumber: dayNumber)
    }

    static func formatISO(year: Int, month: Int, day: Int) -> String {
        "\(pad4(year))-\(pad2(month))-\(pad2(day))"
    }

    static func formatMonthDay(month: Int, day: Int, locale: Locale? = nil) -> String {
        guard let locale else { return "\(pad2(month))/\(pad2(day))" }
        if locale.language.languageCode?.identifier == "ja" {
            return "\(month)月\(day)日"
        }
        let utc = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = utc
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = utc
        comps.year = 2024
        comps.month = month
        comps.day = day
        if let date = comps.date {
            return formatter.string(from: date)
        }
        return "\(pad2(month))/\(pad2(day))"
    }

    static func formatMonthDay(_ iso: String?, locale: Locale? = nil) -> String? {
        parseISODate(iso)?.monthDayLabel(locale: locale)
    }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        let r = a % b
        return (r != 0 && ((r < 0) != (b < 0))) ? q - 1 : q
    }

    private static func floorMod(_ a: Int, _ b: Int) -> Int {
        let r = a % b
        return r < 0 ? r + b : r
    }

    private static func pad2(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    private static func pad4(_ value: Int) -> String {
        if value >= 1000 { return "\(value)" }
        if value >= 100 { return "0\(value)" }
        if value >= 10 { return "00\(value)" }
        return "000\(value)"
    }

    // MARK: - Layout Engine

    private struct DatedGoal {
        let input: LAATodayGoalsTimelineGoalInput
        let date: CivilDate
    }

    private struct RawTick {
        let startDay: Int
        let endDay: Int
        let label: String
    }

    static func layout(
        today: String,
        goals: [LAATodayGoalsTimelineGoalInput],
        metrics: Metrics = .phone,
        locale: Locale? = nil
    ) -> Result {
        let todayDate = parseISODate(today) ?? CivilDate(
            year: 2026,
            month: 1,
            day: 1,
            dayNumber: daysFromCivil(year: 2026, month: 1, day: 1)
        )
        let shortCutDay = addMonths(todayDate, months: 3).dayNumber
        let midCutDate = addMonths(todayDate, months: 12)
        let midCutDay = midCutDate.dayNumber

        var overdueInputs: [DatedGoal] = []
        var shortInputs: [DatedGoal] = []
        var midInputs: [DatedGoal] = []
        var longInputs: [DatedGoal] = []
        var anytimeInputs: [LAATodayGoalsTimelineGoalInput] = []
        var doneInputs: [(input: LAATodayGoalsTimelineGoalInput, date: CivilDate?)] = []

        for goal in goals {
            if goal.status == .completed {
                doneInputs.append((goal, parseISODate(goal.targetDate)))
                continue
            }
            guard let parsed = parseISODate(goal.targetDate) else {
                anytimeInputs.append(goal)
                continue
            }
            let dated = DatedGoal(input: goal, date: parsed)
            if parsed.dayNumber < todayDate.dayNumber {
                overdueInputs.append(dated)
            } else if parsed.dayNumber <= shortCutDay {
                shortInputs.append(dated)
            } else if parsed.dayNumber <= midCutDay {
                midInputs.append(dated)
            } else {
                longInputs.append(dated)
            }
        }

        let byDateThenID: (DatedGoal, DatedGoal) -> Bool = { lhs, rhs in
            if lhs.date.dayNumber != rhs.date.dayNumber {
                return lhs.date.dayNumber < rhs.date.dayNumber
            }
            return lhs.input.id < rhs.input.id
        }
        overdueInputs.sort(by: byDateThenID)
        shortInputs.sort(by: byDateThenID)
        midInputs.sort(by: byDateThenID)
        longInputs.sort(by: byDateThenID)
        anytimeInputs.sort { $0.id < $1.id }
        doneInputs.sort { lhs, rhs in
            let ld = lhs.date?.dayNumber ?? Int.max
            let rd = rhs.date?.dayNumber ?? Int.max
            if ld != rd { return ld < rd }
            return lhs.input.id < rhs.input.id
        }

        var cursorY: Double = 0
        var axisRows: [AxisRow] = []
        var allTicks: [TickRow] = []

        // 1. Overdue zone (above Now, present only when overdue goals exist)
        var overdueRows: [GoalRow] = []
        if !overdueInputs.isEmpty {
            axisRows.append(.overdueHeader(y: cursorY, height: metrics.overdueHeaderHeight))
            cursorY += metrics.overdueHeaderHeight

            for (index, item) in overdueInputs.enumerated() {
                let row = makeGoalRow(
                    input: item.input,
                    date: item.date,
                    todayDay: todayDate.dayNumber,
                    band: nil,
                    isOverdue: true,
                    y: cursorY,
                    showsTopRule: index > 0,
                    metrics: metrics,
                    locale: locale
                )
                overdueRows.append(row)
                axisRows.append(.goal(row))
                cursorY += row.height
            }
        }

        // 2. Now marker row
        axisRows.append(.nowMarker(
            dateLabel: todayDate.monthDayLabel(locale: locale),
            dayNumber: todayDate.dayNumber,
            y: cursorY,
            height: metrics.nowRowHeight
        ))
        cursorY += metrics.nowRowHeight

        // 3. Short, Mid, Long bands with non-linear ticks (monthly / quarterly / yearly)
        var lastLabeledYear = todayDate.year

        let shortTicks = [1, 2, 3].map { offset -> RawTick in
            let tickDate = monthStart(year: todayDate.year, month: todayDate.month + offset)
            let label = tickLabel(for: tickDate, lastLabeledYear: &lastLabeledYear, locale: locale)
            return RawTick(startDay: tickDate.dayNumber, endDay: tickDate.dayNumber, label: label)
        }
        let midTicks = [6, 9, 12].map { offset -> RawTick in
            let tickDate = monthStart(year: todayDate.year, month: todayDate.month + offset)
            let label = tickLabel(for: tickDate, lastLabeledYear: &lastLabeledYear, locale: locale)
            return RawTick(startDay: tickDate.dayNumber, endDay: tickDate.dayNumber, label: label)
        }
        let firstLongYear = midCutDate.year + 1

        var bands: [BandSection] = []
        var bandRanges: [BandRange] = []

        let shortSection = buildFixedTickBand(
            band: .short,
            goals: shortInputs,
            rawTicks: shortTicks,
            todayDay: todayDate.dayNumber,
            cursorY: &cursorY,
            axisRows: &axisRows,
            allTicks: &allTicks,
            metrics: metrics,
            locale: locale
        )
        bands.append(shortSection)
        bandRanges.append(BandRange(
            band: .short,
            minY: shortSection.minY,
            maxY: shortSection.maxY,
            goalCount: shortSection.goalCount
        ))

        let midSection = buildFixedTickBand(
            band: .mid,
            goals: midInputs,
            rawTicks: midTicks,
            todayDay: todayDate.dayNumber,
            cursorY: &cursorY,
            axisRows: &axisRows,
            allTicks: &allTicks,
            metrics: metrics,
            locale: locale
        )
        bands.append(midSection)
        bandRanges.append(BandRange(
            band: .mid,
            minY: midSection.minY,
            maxY: midSection.maxY,
            goalCount: midSection.goalCount
        ))

        let longSection = buildLongBand(
            goals: longInputs,
            firstYear: firstLongYear,
            todayDay: todayDate.dayNumber,
            cursorY: &cursorY,
            axisRows: &axisRows,
            allTicks: &allTicks,
            metrics: metrics,
            locale: locale
        )
        bands.append(longSection)
        bandRanges.append(BandRange(
            band: .long,
            minY: longSection.minY,
            maxY: longSection.maxY,
            goalCount: longSection.goalCount
        ))

        // 4. Anytime strip (open goals without valid targetDate)
        let anytimeRows = anytimeInputs.map { input in
            makeGoalRow(
                input: input,
                date: nil,
                todayDay: todayDate.dayNumber,
                band: nil,
                isOverdue: false,
                y: 0,
                showsTopRule: false,
                metrics: metrics,
                locale: locale
            )
        }

        // 5. Done group (completed goals, folded by default in UI)
        let doneRows = doneInputs.map { pair in
            makeGoalRow(
                input: pair.input,
                date: pair.date,
                todayDay: todayDate.dayNumber,
                band: nil,
                isOverdue: false,
                y: 0,
                showsTopRule: false,
                metrics: metrics,
                locale: locale
            )
        }

        return Result(
            todayISO: todayDate.isoString,
            todayLabel: todayDate.monthDayLabel(locale: locale),
            todayDay: todayDate.dayNumber,
            overdue: overdueRows,
            anytime: anytimeRows,
            done: doneRows,
            axisRows: axisRows,
            bands: bands,
            bandRanges: bandRanges,
            ticks: allTicks,
            totalAxisHeight: cursorY
        )
    }

    // MARK: - Band & Tick Helpers

    private static func tickLabel(for date: CivilDate, lastLabeledYear: inout Int, locale: Locale?) -> String {
        let isJapanese = locale?.language.languageCode?.identifier == "ja"
        if date.year > lastLabeledYear {
            lastLabeledYear = date.year
            return isJapanese ? "\(date.year)年" : "\(date.year)"
        }
        if let locale {
            if isJapanese {
                return "\(date.month)月"
            }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = Calendar(identifier: .gregorian)
            let symbols = formatter.shortStandaloneMonthSymbols ?? []
            if date.month >= 1, date.month <= symbols.count {
                return symbols[date.month - 1]
            }
        }
        return monthAbbreviations[date.month - 1]
    }

    private static func buildFixedTickBand(
        band: LAATodayGoalsTimelineBand,
        goals: [DatedGoal],
        rawTicks: [RawTick],
        todayDay: Int,
        cursorY: inout Double,
        axisRows: inout [AxisRow],
        allTicks: inout [TickRow],
        metrics: Metrics,
        locale: Locale?
    ) -> BandSection {
        let minY = cursorY
        axisRows.append(.bandHeader(band: band, y: cursorY, height: metrics.bandHeaderHeight))
        cursorY += metrics.bandHeaderHeight

        var sectionRows: [AxisRow] = []
        var tickIndex = 0
        var tickSeq = 0
        var previousWasGoal = false

        func emitMergedTicks(_ slice: ArraySlice<RawTick>) {
            guard let first = slice.first, let last = slice.last else { return }
            let label = slice.count == 1 ? first.label : "\(first.label)–\(last.label)"
            let row = TickRow(
                id: "axis.tick.\(band.rawValue).\(tickSeq)",
                band: band,
                label: label,
                startDay: first.startDay,
                endDay: last.endDay,
                y: cursorY,
                height: metrics.tickHeight
            )
            tickSeq += 1
            cursorY += row.height
            let item = AxisRow.tick(row)
            sectionRows.append(item)
            axisRows.append(item)
            allTicks.append(row)
            previousWasGoal = false
        }

        for goal in goals {
            let startTick = tickIndex
            while tickIndex < rawTicks.count && rawTicks[tickIndex].startDay <= goal.date.dayNumber {
                tickIndex += 1
            }
            if tickIndex > startTick {
                emitMergedTicks(rawTicks[startTick..<tickIndex])
            }
            let row = makeGoalRow(
                input: goal.input,
                date: goal.date,
                todayDay: todayDay,
                band: band,
                isOverdue: false,
                y: cursorY,
                showsTopRule: previousWasGoal,
                metrics: metrics,
                locale: locale
            )
            cursorY += row.height
            let item = AxisRow.goal(row)
            sectionRows.append(item)
            axisRows.append(item)
            previousWasGoal = true
        }

        if tickIndex < rawTicks.count {
            emitMergedTicks(rawTicks[tickIndex..<rawTicks.count])
        }

        return BandSection(
            band: band,
            headerY: minY,
            minY: minY,
            maxY: cursorY,
            rows: sectionRows,
            goalCount: goals.count
        )
    }

    /// Long zone: yearly ticks starting at `firstYear` through the last goal's year.
    /// Collapses empty multi-year spans analytically in O(goals) time so far-future goals
    /// (e.g., 10+ years out) always remain within a bounded vertical height.
    private static func buildLongBand(
        goals: [DatedGoal],
        firstYear: Int,
        todayDay: Int,
        cursorY: inout Double,
        axisRows: inout [AxisRow],
        allTicks: inout [TickRow],
        metrics: Metrics,
        locale: Locale?
    ) -> BandSection {
        let minY = cursorY
        axisRows.append(.bandHeader(band: .long, y: cursorY, height: metrics.bandHeaderHeight))
        cursorY += metrics.bandHeaderHeight

        var sectionRows: [AxisRow] = []
        var tickSeq = 0
        var previousWasGoal = false

        func emitYearTick(from startYear: Int, to endYear: Int) {
            let startDay = daysFromCivil(year: startYear, month: 1, day: 1)
            let endDay = daysFromCivil(year: endYear, month: 1, day: 1)
            let label: String
            if locale?.language.languageCode?.identifier == "ja" {
                label = startYear == endYear ? "\(startYear)年" : "\(startYear)年–\(endYear)年"
            } else {
                label = startYear == endYear ? "\(startYear)" : "\(startYear)–\(endYear)"
            }
            let row = TickRow(
                id: "axis.tick.long.\(tickSeq)",
                band: .long,
                label: label,
                startDay: startDay,
                endDay: endDay,
                y: cursorY,
                height: metrics.tickHeight
            )
            tickSeq += 1
            cursorY += row.height
            let item = AxisRow.tick(row)
            sectionRows.append(item)
            axisRows.append(item)
            allTicks.append(row)
            previousWasGoal = false
        }

        if goals.isEmpty {
            emitYearTick(from: firstYear, to: firstYear)
        } else {
            var nextYear = firstYear
            for goal in goals {
                let goalYear = goal.date.year
                if goalYear >= nextYear {
                    emitYearTick(from: nextYear, to: goalYear)
                    nextYear = goalYear + 1
                }
                let row = makeGoalRow(
                    input: goal.input,
                    date: goal.date,
                    todayDay: todayDay,
                    band: .long,
                    isOverdue: false,
                    y: cursorY,
                    showsTopRule: previousWasGoal,
                    metrics: metrics,
                    locale: locale
                )
                cursorY += row.height
                let item = AxisRow.goal(row)
                sectionRows.append(item)
                axisRows.append(item)
                previousWasGoal = true
            }
        }

        return BandSection(
            band: .long,
            headerY: minY,
            minY: minY,
            maxY: cursorY,
            rows: sectionRows,
            goalCount: goals.count
        )
    }

    // MARK: - Goal Row & Milestone Nodes

    private static func makeGoalRow(
        input: LAATodayGoalsTimelineGoalInput,
        date: CivilDate?,
        todayDay: Int,
        band: LAATodayGoalsTimelineBand?,
        isOverdue: Bool,
        y: Double,
        showsTopRule: Bool,
        metrics: Metrics,
        locale: Locale?
    ) -> GoalRow {
        let milestones = input.milestones
        let totalCount = milestones.count
        var doneMilestones: [(input: LAATodayGoalsTimelineMilestoneInput, date: CivilDate?)] = []
        var openMilestones: [(input: LAATodayGoalsTimelineMilestoneInput, date: CivilDate?, overdue: Bool)] = []

        for ms in milestones {
            let parsed = parseISODate(ms.targetDate)
            if ms.done {
                doneMilestones.append((ms, parsed))
            } else {
                let msOverdue = parsed.map { $0.dayNumber < todayDay } ?? false
                openMilestones.append((ms, parsed, msOverdue))
            }
        }

        doneMilestones.sort { lhs, rhs in
            let ld = lhs.date?.dayNumber ?? Int.max
            let rd = rhs.date?.dayNumber ?? Int.max
            if ld != rd { return ld < rd }
            return lhs.input.id < rhs.input.id
        }
        openMilestones.sort { lhs, rhs in
            let ld = lhs.date?.dayNumber ?? Int.max
            let rd = rhs.date?.dayNumber ?? Int.max
            if ld != rd { return ld < rd }
            return lhs.input.id < rhs.input.id
        }

        var nodes: [MilestoneNode] = []
        nodes.reserveCapacity(totalCount)
        if totalCount > 0 {
            var index = 0
            for item in doneMilestones {
                index += 1
                nodes.append(MilestoneNode(
                    id: item.input.id,
                    title: item.input.title,
                    targetDate: item.input.targetDate,
                    shortDateLabel: item.date?.monthDayLabel(locale: locale),
                    state: .done,
                    fraction: Double(index) / Double(totalCount)
                ))
            }
            for item in openMilestones {
                index += 1
                nodes.append(MilestoneNode(
                    id: item.input.id,
                    title: item.input.title,
                    targetDate: item.input.targetDate,
                    shortDateLabel: item.date?.monthDayLabel(locale: locale),
                    state: item.overdue ? .overdue : .open,
                    fraction: Double(index) / Double(totalCount)
                ))
            }
        }

        let nextMilestone: NextMilestone? = openMilestones.first.map { first in
            NextMilestone(
                id: first.input.id,
                title: first.input.title,
                targetDate: first.input.targetDate,
                shortDateLabel: first.date?.monthDayLabel(locale: locale),
                isOverdue: first.overdue
            )
        }

        let doneCount = doneMilestones.count
        let progressFraction = totalCount > 0 ? Double(doneCount) / Double(totalCount) : 0
        let explicitTag: LAATodayGoalsTimelineBand? = {
            guard input.explicitHorizon, let band, let explicit = input.horizon, explicit != band else {
                return nil
            }
            return explicit
        }()

        let height = metrics.goalRowHeight(
            hasMilestones: totalCount > 0,
            hasNextMilestone: nextMilestone != nil
        )

        return GoalRow(
            id: input.id,
            title: input.title,
            targetDate: input.targetDate,
            targetDay: date?.dayNumber,
            shortDateLabel: date?.monthDayLabel(locale: locale),
            status: input.status,
            band: band,
            explicitHorizonTag: explicitTag,
            isOverdue: isOverdue,
            doneCount: doneCount,
            totalCount: totalCount,
            progressFraction: progressFraction,
            milestoneNodes: nodes,
            nextMilestone: nextMilestone,
            y: y,
            height: height,
            showsTopRule: showsTopRule
        )
    }
}
#endif
