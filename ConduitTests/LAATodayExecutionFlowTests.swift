#if LAA_BUILD
import Foundation
import LAAKit
import XCTest
@testable import Conduit

final class LAATodayExecutionFlowTests: XCTestCase {
    private func jstDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testScheduleFlowComputesDoneNowNextWithStrictLessThanBoundaries() {
        let e1 = LAATodayFocusEntry(
            id: "e1",
            title: "Morning Sync",
            start: jstDate(2026, 12, 26, 9, 0),
            end: jstDate(2026, 12, 26, 10, 0)
        )
        let e2 = LAATodayFocusEntry(
            id: "e2",
            title: "Design Review",
            start: jstDate(2026, 12, 26, 10, 0),
            end: jstDate(2026, 12, 26, 11, 30)
        )
        let e3 = LAATodayFocusEntry(
            id: "e3",
            title: "Release Gate",
            start: jstDate(2026, 12, 26, 14, 0),
            end: jstDate(2026, 12, 26, 15, 0)
        )

        // Exact boundary now == e1.end == e2.start: e1 is Done, e2 is Now, e3 is Next.
        let atBoundary = LAATodayExecutionFlowModel.scheduleSummary(
            entries: [e3, e1, e2],
            now: jstDate(2026, 12, 26, 10, 0)
        )
        XCTAssertEqual(atBoundary.doneCount, 1)
        XCTAssertEqual(atBoundary.active?.id, "e2")
        XCTAssertEqual(atBoundary.next?.id, "e3")
        XCTAssertEqual(atBoundary.remainingCount, 2)
        XCTAssertEqual(atBoundary.stages.map(\.number), ["01", "02", "03"])
        XCTAssertEqual(atBoundary.stages.filter(\.isFocal).map(\.id), ["02"])
        XCTAssertEqual(atBoundary.stages[1].headline, "Design Review")
        XCTAssertEqual(atBoundary.stages[2].headline, "Release Gate")

        // Gap between e2 and e3: Now is Open, single focal shifts cleanly to 03 Next.
        let between = LAATodayExecutionFlowModel.scheduleSummary(
            entries: [e1, e2, e3],
            now: jstDate(2026, 12, 26, 12, 0)
        )
        XCTAssertEqual(between.doneCount, 2)
        XCTAssertNil(between.active)
        XCTAssertEqual(between.next?.id, "e3")
        XCTAssertEqual(between.stages.filter(\.isFocal).map(\.id), ["03"])
        XCTAssertEqual(between.stages[1].headline, "Open")
        XCTAssertEqual(between.stages[2].headline, "Release Gate")

        // After all events finish: 0 focal stages, Clear next.
        let finished = LAATodayExecutionFlowModel.scheduleSummary(
            entries: [e1, e2, e3],
            now: jstDate(2026, 12, 26, 15, 0)
        )
        XCTAssertEqual(finished.doneCount, 3)
        XCTAssertEqual(finished.remainingCount, 0)
        XCTAssertTrue(finished.stages.filter(\.isFocal).isEmpty)
        XCTAssertEqual(finished.stages[2].headline, "Clear")
    }

    func testPaymentsRuledMetricsReflectPaidUpcomingAndAnnualToggle() {
        let items = [
            LAARecurringPayment(
                id: "p1", source: .personal, editable: true, name: "X", plan: "",
                category: "other", iconKey: "x", amount: 1000, currency: "JPY",
                billingYen: 1000, monthlyYen: 1000, cadence: "monthly",
                billingDay: 3, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "p2", source: .ledger, editable: false, name: "Claude", plan: "Max",
                category: "ai", iconKey: "claude", amount: 30000, currency: "JPY",
                billingYen: 30000, monthlyYen: 30000, cadence: "monthly",
                billingDay: 20, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []
            ),
        ]
        let summary = LAATodayPaymentsEngine.project(
            items: items,
            paidOverrides: [:],
            year: 2026,
            month: 12,
            today: jstDate(2026, 12, 10, 9)
        )

        let monthly = LAATodayExecutionFlowModel.paymentsMetrics(summary: summary, annualSum: nil, showAnnual: false)
        XCTAssertEqual(monthly.map(\.id), ["paid", "upcoming", "total"])
        XCTAssertEqual(monthly.filter(\.emphasize).map(\.id), ["upcoming"])
        XCTAssertEqual(monthly[0].value, "¥1,000")
        XCTAssertEqual(monthly[1].value, "¥30,000")
        XCTAssertEqual(monthly[2].value, "¥31,000")

        let annual = LAATodayExecutionFlowModel.paymentsMetrics(summary: summary, annualSum: 372_000, showAnnual: true)
        XCTAssertEqual(annual.filter(\.emphasize).map(\.id), ["total"])
        XCTAssertEqual(annual[2].value, "¥372,000")
    }

    func testRoutineRuledMetricsExcludePausedAndTrackCurrentOrNext() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let items = [
            LAAOwnerRoutineItem(id: "r1", period: "起床後", time: "07:00", name: "起床", action: "水", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 30),
            LAAOwnerRoutineItem(id: "r2", period: "午前", time: "09:00", name: "英語", action: "読む", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 60),
            LAAOwnerRoutineItem(id: "r3", period: "夜", time: "21:00", name: "振り返り", action: "書く", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 30),
            LAAOwnerRoutineItem(id: "r4", period: "夜", time: "22:00", name: "休止中", action: "なし", firstStep: nil, goalId: nil, status: "paused", durationMinutes: 30),
        ]

        let duringR2 = LAATodayExecutionFlowModel.routineMetrics(
            items: items,
            checkedIDs: ["r1"],
            now: jstDate(2026, 12, 26, 9, 15),
            calendar: cal
        )
        XCTAssertEqual(duringR2.map(\.id), ["done", "focus", "left"])
        XCTAssertEqual(duringR2[0].value, "1/3")
        XCTAssertEqual(duringR2[1].label, "Now")
        XCTAssertEqual(duringR2[1].value, "英語")
        XCTAssertEqual(duringR2[1].targetID, "r2")
        XCTAssertEqual(duringR2.filter(\.emphasize).map(\.id), ["focus"])
        XCTAssertEqual(duringR2[2].value, "2")

        let allDone = LAATodayExecutionFlowModel.routineMetrics(
            items: items,
            checkedIDs: ["r1", "r2", "r3"],
            now: jstDate(2026, 12, 26, 22, 0),
            calendar: cal
        )
        XCTAssertEqual(allDone[0].value, "3/3")
        XCTAssertEqual(allDone[1].value, "All set")
        XCTAssertEqual(allDone[2].value, "0")
        XCTAssertTrue(allDone.filter(\.emphasize).isEmpty)
    }
}
#endif
