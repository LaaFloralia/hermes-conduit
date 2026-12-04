#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAATodayRoutineTests: XCTestCase {
    private func makeItem(
        id: String,
        period: String,
        time: String? = nil,
        name: String,
        status: String = "adopted"
    ) -> LAAOwnerRoutineItem {
        LAAOwnerRoutineItem(
            id: id,
            period: period,
            time: time,
            name: name,
            action: name,
            firstStep: nil,
            goalId: "g-foundation",
            status: status
        )
    }

    func testGroupingRespectsCanonicalPeriodOrderAndCustomPeriods() {
        let items = [
            makeItem(id: "h1", period: "夜", time: "19:00", name: "夕食"),
            makeItem(id: "h2", period: "起床後", time: "06:30", name: "起床・光・水"),
            makeItem(id: "h3", period: "カスタム枠", time: nil, name: "特別メモ"),
            makeItem(id: "h4", period: "午前", time: "07:30", name: "通勤学習"),
        ]
        let groups = LAATodayRoutineEngine.grouped(items)
        XCTAssertEqual(groups.map(\.period), ["起床後", "午前", "夜", "カスタム枠"])
    }

    func testFilteringAndProgressExcludePausedItems() {
        let items = [
            makeItem(id: "h1", period: "起床後", time: "06:30", name: "起床", status: "adopted"),
            makeItem(id: "h2", period: "平日", time: nil, name: "英語", status: "draft"),
            makeItem(id: "h3", period: "夜", time: "21:00", name: "休止項目", status: "paused"),
        ]
        XCTAssertEqual(LAATodayRoutineEngine.filtered(items, by: .active).map(\.id), ["h1", "h2"])
        XCTAssertEqual(LAATodayRoutineEngine.filtered(items, by: .timed).map(\.id), ["h1"])
        XCTAssertEqual(LAATodayRoutineEngine.filtered(items, by: .all).map(\.id), ["h1", "h2", "h3"])

        let prog = LAATodayRoutineEngine.progress(items: items, checkedIDs: ["h1", "h3"])
        XCTAssertEqual(prog, LAAOwnerRoutineProgress(done: 1, total: 2))
    }

    func testDateShiftingAndTimeFormatting() {
        XCTAssertEqual(LAATodayRoutineEngine.shiftISODate("2026-12-05", byDays: -1), "2026-12-04")
        XCTAssertEqual(LAATodayRoutineEngine.shiftISODate("2026-12-31", byDays: 1), "2027-01-01")
        XCTAssertEqual(LAATodayRoutineEngine.formatTime(hour: 6, minute: 5), "06:05")
        let parsed = LAATodayRoutineEngine.parseTime("22:45")
        XCTAssertEqual(parsed?.hour, 22)
        XCTAssertEqual(parsed?.minute, 45)
        XCTAssertNil(LAATodayRoutineEngine.parseTime("25:00"))
    }
}
#endif
