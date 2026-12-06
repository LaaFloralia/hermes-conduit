#if LAA_BUILD
import Foundation

@main
enum GoalsTimelineLayoutTests {
    static func main() {
        testCivilDateMathAndLeapDays()
        testOrderingByDateThenID()
        testBandBoundaries()
        testOverdueDetectionRelativeToToday()
        testNilAndMalformedDates()
        testSameDateStacking()
        testMilestoneNodesAndNextMilestone()
        testTenYearGoalBoundedHeight()
        testSpecimenTickMerging()
        testExplicitHorizonTagAndNoHiddenRows()
        print("goals-timeline: all checks ok")
    }

    private static func testCivilDateMathAndLeapDays() {
        // Epoch check
        precondition(LAATodayGoalsTimelineLayout.daysFromCivil(year: 1970, month: 1, day: 1) == 0, "epoch day must be 0")
        // Leap day rules: 2028 & 2000 are leap years; 2027 & 1900 are not
        let feb28 = LAATodayGoalsTimelineLayout.parseISODate("2028-02-28")
        let feb29 = LAATodayGoalsTimelineLayout.parseISODate("2028-02-29")
        let mar01 = LAATodayGoalsTimelineLayout.parseISODate("2028-03-01")
        precondition(feb28 != nil && feb29 != nil && mar01 != nil, "2028 leap day must parse")
        precondition(feb29!.dayNumber == feb28!.dayNumber + 1, "2028-02-29 must follow 2028-02-28")
        precondition(mar01!.dayNumber == feb29!.dayNumber + 1, "2028-03-01 must follow 2028-02-29")
        precondition(LAATodayGoalsTimelineLayout.parseISODate("2000-02-29") != nil, "2000-02-29 is valid")
        precondition(LAATodayGoalsTimelineLayout.parseISODate("2027-02-29") == nil, "2027-02-29 must be rejected")
        precondition(LAATodayGoalsTimelineLayout.parseISODate("1900-02-29") == nil, "1900-02-29 must be rejected")

        // Leap-day today input: 2028-02-29
        // Short cut = 2028-05-29; Mid cut = 2029-02-28 (clamped from Feb 29)
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-late", title: "Yesterday", targetDate: "2028-02-28"),
            LAATodayGoalsTimelineGoalInput(id: "g-today", title: "Leap Today", targetDate: "2028-02-29"),
            LAATodayGoalsTimelineGoalInput(id: "g-short-edge", title: "Short Edge", targetDate: "2028-05-29"),
            LAATodayGoalsTimelineGoalInput(id: "g-mid-start", title: "Mid Start", targetDate: "2028-05-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-mid-edge", title: "Mid Edge", targetDate: "2029-02-28"),
            LAATodayGoalsTimelineGoalInput(id: "g-long-start", title: "Long Start", targetDate: "2029-03-01"),
            LAATodayGoalsTimelineGoalInput(id: "g-next-leap", title: "Next Leap", targetDate: "2032-02-29"),
            LAATodayGoalsTimelineGoalInput(id: "g-bad-leap", title: "Invalid Leap", targetDate: "2029-02-29"),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2028-02-29", goals: goals)
        precondition(result.todayLabel == "02/29", "today label on leap day should be 02/29")
        precondition(result.overdue.map(\.id) == ["g-late"], "2028-02-28 must be overdue relative to 2028-02-29")
        precondition(goalIDs(in: result, band: .short) == ["g-today", "g-short-edge"], "short band on leap-day today")
        precondition(goalIDs(in: result, band: .mid) == ["g-mid-start", "g-mid-edge"], "mid band clamps 12m to 2029-02-28")
        precondition(goalIDs(in: result, band: .long) == ["g-long-start", "g-next-leap"], "long band starts 2029-03-01")
        precondition(result.anytime.map(\.id) == ["g-bad-leap"], "non-leap 2029-02-29 falls into Anytime")
        print("leap-day input: ok")
    }

    private static func testOrderingByDateThenID() {
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-c", targetDate: "2027-01-15"),
            LAATodayGoalsTimelineGoalInput(id: "g-a", targetDate: "2027-01-15"),
            LAATodayGoalsTimelineGoalInput(id: "g-b", targetDate: "2026-12-20"),
            LAATodayGoalsTimelineGoalInput(id: "g-late-z", targetDate: "2026-11-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-late-a", targetDate: "2026-11-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-late-early", targetDate: "2026-11-01"),
            LAATodayGoalsTimelineGoalInput(id: "g-any-b", targetDate: nil),
            LAATodayGoalsTimelineGoalInput(id: "g-any-a", targetDate: nil),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: goals)
        precondition(result.overdue.map(\.id) == ["g-late-early", "g-late-a", "g-late-z"], "overdue ordered by date then id")
        precondition(goalIDs(in: result, band: .short) == ["g-b", "g-a", "g-c"], "short ordered by date then id")
        precondition(result.anytime.map(\.id) == ["g-any-a", "g-any-b"], "anytime ordered by id")
        verifyMonotonicAxisY(result)
        print("ordering by date then id: ok")
    }

    private static func testBandBoundaries() {
        // today = 2026-11-30 -> +3m = 2027-02-28 (clamped), +12m = 2027-11-30
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-0", targetDate: "2026-11-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-1", targetDate: "2027-02-28"),
            LAATodayGoalsTimelineGoalInput(id: "g-2", targetDate: "2027-03-01"),
            LAATodayGoalsTimelineGoalInput(id: "g-3", targetDate: "2027-11-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-4", targetDate: "2027-12-01"),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-11-30", goals: goals)
        precondition(result.overdue.isEmpty, "today itself is not overdue")
        precondition(goalIDs(in: result, band: .short) == ["g-0", "g-1"], "short = [today, today+3m]")
        precondition(goalIDs(in: result, band: .mid) == ["g-2", "g-3"], "mid = (today+3m, today+12m]")
        precondition(goalIDs(in: result, band: .long) == ["g-4"], "long = (today+12m, +inf)")

        precondition(result.bandRanges.count == 3, "three band ranges")
        precondition(result.bandRanges[0].band == .short && result.bandRanges[0].goalCount == 2)
        precondition(result.bandRanges[1].band == .mid && result.bandRanges[1].goalCount == 2)
        precondition(result.bandRanges[2].band == .long && result.bandRanges[2].goalCount == 1)
        precondition(result.bandRanges[0].maxY == result.bandRanges[1].minY, "mid starts right after short")
        precondition(result.bandRanges[1].maxY == result.bandRanges[2].minY, "long starts right after mid")
        verifyMonotonicAxisY(result)
        print("band boundaries: ok")
    }

    private static func testOverdueDetectionRelativeToToday() {
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-past-open", targetDate: "2026-12-06", status: .adopted),
            LAATodayGoalsTimelineGoalInput(id: "g-past-draft", targetDate: "2026-12-01", status: .draft),
            LAATodayGoalsTimelineGoalInput(id: "g-past-done", targetDate: "2026-11-15", status: .completed),
            LAATodayGoalsTimelineGoalInput(id: "g-today-open", targetDate: "2026-12-07", status: .adopted),
            LAATodayGoalsTimelineGoalInput(id: "g-tomorrow", targetDate: "2026-12-08", status: .adopted),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: goals)
        precondition(result.overdue.map(\.id) == ["g-past-draft", "g-past-open"], "only non-completed past dates are overdue")
        precondition(result.overdue.allSatisfy(\.isOverdue), "overdue rows carry isOverdue == true")
        precondition(result.done.map(\.id) == ["g-past-done"], "completed past goal belongs in Done, not Overdue")
        precondition(result.done.allSatisfy { !$0.isOverdue }, "done goals are not marked overdue")
        precondition(goalIDs(in: result, band: .short) == ["g-today-open", "g-tomorrow"], "today and tomorrow sit in Short")

        // Verify overdue rows appear BEFORE Now marker on axisRows
        let nowIdx = result.axisRows.firstIndex {
            if case .nowMarker = $0 { return true }
            return false
        }!
        let firstOverdueIdx = result.axisRows.firstIndex {
            if case .goal(let g) = $0, g.id == "g-past-open" { return true }
            return false
        }!
        let todayIdx = result.axisRows.firstIndex {
            if case .goal(let g) = $0, g.id == "g-today-open" { return true }
            return false
        }!
        precondition(firstOverdueIdx < nowIdx && nowIdx < todayIdx, "Overdue < Now < Short")
        print("overdue detection: ok")
    }

    private static func testNilAndMalformedDates() {
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-nil", targetDate: nil),
            LAATodayGoalsTimelineGoalInput(id: "g-empty", targetDate: ""),
            LAATodayGoalsTimelineGoalInput(id: "g-garbage", targetDate: "someday"),
            LAATodayGoalsTimelineGoalInput(id: "g-month13", targetDate: "2027-13-01"),
            LAATodayGoalsTimelineGoalInput(id: "g-day32", targetDate: "2027-01-32"),
            LAATodayGoalsTimelineGoalInput(id: "g-short-fmt", targetDate: "2027-1-5"),
            LAATodayGoalsTimelineGoalInput(id: "g-timestamp", targetDate: "2027-01-15T00:00:00Z"),
            LAATodayGoalsTimelineGoalInput(id: "g-valid", targetDate: "2027-01-15"),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: goals)
        precondition(goalIDs(in: result, band: .short) == ["g-valid"], "only strict YYYY-MM-DD enters axis")
        precondition(result.anytime.count == 7, "all nil and malformed dates fall into Anytime")
        precondition(Set(result.anytime.map(\.id)) == Set(["g-nil", "g-empty", "g-garbage", "g-month13", "g-day32", "g-short-fmt", "g-timestamp"]))
        precondition(result.orderedGoalIDs.count == goals.count, "no row is ever hidden")
        print("nil and malformed dates: ok")
    }

    private static func testSameDateStacking() {
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-3", title: "Third", targetDate: "2027-01-20"),
            LAATodayGoalsTimelineGoalInput(id: "g-1", title: "First", targetDate: "2027-01-20"),
            LAATodayGoalsTimelineGoalInput(id: "g-2", title: "Second", targetDate: "2027-01-20"),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: goals)
        let rows = result.axisRows.compactMap { item -> LAATodayGoalsTimelineLayout.GoalRow? in
            if case .goal(let g) = item { return g }
            return nil
        }
        precondition(rows.map(\.id) == ["g-1", "g-2", "g-3"], "same-date goals stack sorted by id")
        precondition(!rows[0].showsTopRule, "first goal after tick has no top rule")
        precondition(rows[1].showsTopRule && rows[2].showsTopRule, "stacked consecutive goals have top rules")
        precondition(rows[0].maxY == rows[1].y && rows[1].maxY == rows[2].y, "stacked rows do not overlap")
        precondition(rows.allSatisfy { $0.height > 0 }, "all stacked rows have positive height")
        verifyMonotonicAxisY(result)
        print("same-date stacking: ok")
    }

    private static func testMilestoneNodesAndNextMilestone() {
        let goal = LAATodayGoalsTimelineGoalInput(
            id: "g-ms",
            title: "Ship",
            targetDate: "2026-12-20",
            status: .adopted,
            milestones: [
                .init(id: "m-open-future", title: "Verify", targetDate: "2026-12-18", done: false),
                .init(id: "m-done-1", title: "Spec", targetDate: "2026-12-05", done: true),
                .init(id: "m-open-late", title: "Receipt", targetDate: "2026-11-30", done: false),
                .init(id: "m-done-2", title: "Design", targetDate: "2026-12-01", done: true),
            ]
        )
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: [goal], metrics: .phone)
        let row = result.axisRows.compactMap { item -> LAATodayGoalsTimelineLayout.GoalRow? in
            if case .goal(let g) = item { return g }
            return nil
        }.first!

        precondition(row.doneCount == 2 && row.totalCount == 4, "done/total counts")
        precondition(abs(row.progressFraction - 0.5) < 0.0001, "progress fraction 2/4")
        precondition(row.milestoneNodes.count == 4, "four milestone nodes")
        precondition(row.milestoneNodes.map(\.state) == [.done, .done, .overdue, .open], "done nodes first, then overdue, then open")
        precondition(row.milestoneNodes.map(\.id) == ["m-done-2", "m-done-1", "m-open-late", "m-open-future"], "milestones ordered by date within done/open groups")
        precondition(abs(row.milestoneNodes[0].fraction - 0.25) < 0.0001)
        precondition(abs(row.milestoneNodes[1].fraction - 0.50) < 0.0001)
        precondition(abs(row.milestoneNodes[2].fraction - 0.75) < 0.0001)
        precondition(abs(row.milestoneNodes[3].fraction - 1.00) < 0.0001)
        precondition(row.nextMilestone?.id == "m-open-late" && row.nextMilestone?.isOverdue == true, "next milestone picks earliest open/overdue")
        precondition(row.nextMilestone?.shortDateLabel == "11/30")
        print("milestone nodes: ok")
    }

    private static func testTenYearGoalBoundedHeight() {
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-near", title: "This month", targetDate: "2026-12-20"),
            LAATodayGoalsTimelineGoalInput(id: "g-10y", title: "Ten years out", targetDate: "2036-06-15"),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: goals, metrics: .phone)
        precondition(result.totalAxisHeight > 0 && result.totalAxisHeight < 500, "10-year goal must stay within bounded height (got \(result.totalAxisHeight))")
        let longTicks = result.ticks.filter { $0.band == .long }
        precondition(longTicks.map(\.label) == ["2028–2036"], "empty years collapse to 2028–2036 (got \(longTicks.map(\.label)))")
        verifyMonotonicAxisY(result)
        print("10-year bounded height (\(Int(result.totalAxisHeight))pt): ok")
    }

    private static func testSpecimenTickMerging() {
        // Matches SPEC.md / goals-iphone-light.html
        let phoneGoals = [
            LAATodayGoalsTimelineGoalInput(id: "g-late", targetDate: "2026-11-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-s1", targetDate: "2026-12-20"),
            LAATodayGoalsTimelineGoalInput(id: "g-s2", targetDate: "2027-01-31"),
            LAATodayGoalsTimelineGoalInput(id: "g-s3", targetDate: "2027-03-01", status: .draft),
            LAATodayGoalsTimelineGoalInput(id: "g-m1", targetDate: "2027-06-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-m2", targetDate: "2027-10-15", status: .paused),
        ]
        let phone = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: phoneGoals, metrics: .phone)
        precondition(phone.ticks.filter { $0.band == .short }.map(\.label) == ["2027", "Feb–Mar"], "iPhone specimen Short ticks")
        precondition(phone.ticks.filter { $0.band == .mid }.map(\.label) == ["Jun", "Sep", "Dec"], "iPhone specimen Mid ticks")

        // Matches SPEC.md / goals-mac-light.html
        let macGoals = [
            LAATodayGoalsTimelineGoalInput(id: "g-s1", targetDate: "2026-12-20"),
            LAATodayGoalsTimelineGoalInput(id: "g-m1", targetDate: "2027-06-30"),
            LAATodayGoalsTimelineGoalInput(id: "g-l1", targetDate: "2028-03-15", status: .draft),
        ]
        let mac = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: macGoals, metrics: .mac)
        precondition(mac.ticks.filter { $0.band == .short }.map(\.label) == ["2027–Mar"], "Mac specimen Short ticks")
        precondition(mac.ticks.filter { $0.band == .mid }.map(\.label) == ["Jun", "Sep–Dec"], "Mac specimen Mid ticks")
        precondition(mac.ticks.filter { $0.band == .long }.map(\.label) == ["2028"], "Mac specimen Long ticks")
        print("specimen tick merging: ok")
    }

    private static func testExplicitHorizonTagAndNoHiddenRows() {
        let goals = [
            LAATodayGoalsTimelineGoalInput(id: "g-override", targetDate: "2026-12-20", horizon: .long, explicitHorizon: true),
            LAATodayGoalsTimelineGoalInput(id: "g-match", targetDate: "2026-12-25", horizon: .short, explicitHorizon: true),
            LAATodayGoalsTimelineGoalInput(id: "g-derived", targetDate: "2026-12-28", horizon: .mid, explicitHorizon: false),
            LAATodayGoalsTimelineGoalInput(id: "g-done", targetDate: "2026-12-01", status: .completed),
            LAATodayGoalsTimelineGoalInput(id: "g-any", targetDate: nil),
        ]
        let result = LAATodayGoalsTimelineLayout.layout(today: "2026-12-07", goals: goals)
        let shortRows = result.bands.first { $0.band == .short }!.rows.compactMap { item -> LAATodayGoalsTimelineLayout.GoalRow? in
            if case .goal(let g) = item { return g }
            return nil
        }
        precondition(shortRows.first { $0.id == "g-override" }?.explicitHorizonTag == .long, "explicit mismatch tagged")
        precondition(shortRows.first { $0.id == "g-match" }?.explicitHorizonTag == nil, "matching explicit horizon untagged")
        precondition(shortRows.first { $0.id == "g-derived" }?.explicitHorizonTag == nil, "derived horizon untagged")
        precondition(result.orderedGoalIDs.count == goals.count, "all goals accounted for")
        print("explicit horizon & completeness: ok")
    }

    private static func goalIDs(in result: LAATodayGoalsTimelineLayout.Result, band: LAATodayGoalsTimelineBand) -> [String] {
        result.bands.first { $0.band == band }!.rows.compactMap { item in
            if case .goal(let g) = item { return g.id }
            return nil
        }
    }

    private static func verifyMonotonicAxisY(_ result: LAATodayGoalsTimelineLayout.Result) {
        var expectedY: Double = 0
        for row in result.axisRows {
            precondition(abs(row.y - expectedY) < 0.0001, "row \(row.id) y=\(row.y) expected \(expectedY)")
            precondition(row.height > 0, "row \(row.id) height must be > 0")
            expectedY = row.maxY
        }
        precondition(abs(result.totalAxisHeight - expectedY) < 0.0001, "totalAxisHeight matches final maxY")
    }
}
#endif
