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

    func testTimelinePlanMatchesScheduleDPackingAndSeparatesFlexibleItems() throws {
        let items = [
            LAAOwnerRoutineItem(id: "r1", period: "起床後", time: "06:30", name: "起床・光・水", action: "水を飲む", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 30),
            LAAOwnerRoutineItem(id: "r2", period: "起床後", time: "06:45", name: "ストレッチ", action: "伸ばす", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 30),
            LAAOwnerRoutineItem(id: "r3", period: "夜", time: "20:30", name: "観察枠", action: "確認", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 90),
            LAAOwnerRoutineItem(id: "r4", period: "週3回", time: nil, name: "筋トレ", action: "自重", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: nil),
        ]
        let plan = LAATodayRoutineEngine.timelinePlan(items: items)
        XCTAssertEqual(plan.flexible.map(\.id), ["r4"])
        XCTAssertEqual(plan.timed.count, 3)

        let p1 = try XCTUnwrap(plan.timed.first { $0.id == "r1" })
        let p2 = try XCTUnwrap(plan.timed.first { $0.id == "r2" })
        let p3 = try XCTUnwrap(plan.timed.first { $0.id == "r3" })
        XCTAssertEqual(p1.columnCount, 2)
        XCTAssertEqual(p2.columnCount, 2)
        XCTAssertNotEqual(p1.column, p2.column)
        XCTAssertEqual(p3.columnCount, 1)
        XCTAssertEqual(p3.timeRangeLabel, "20:30–22:00")
        XCTAssertEqual(p1.categorySlot, .s1)
        XCTAssertEqual(p3.categorySlot, .s5)
        XCTAssertEqual(LAAOwnerRoutineTag.defaultTags.map(\.name), ["平日", "休日", "祝日"])
    }

    func testRoutineTimelineWrapsDenseSameStartClusterWithoutHiding() {
        let items = (0..<5).map { idx in
            LAAOwnerRoutineItem(
                id: "dense-\(idx)",
                period: "起床後",
                time: "06:30",
                name: "朝のルーティン \(idx)",
                action: "実行",
                firstStep: nil,
                goalId: nil,
                status: "adopted",
                durationMinutes: 10 + idx
            )
        }
        let plan = LAATodayRoutineEngine.timelinePlan(items: items, maxColumns: 2, canvasWidth: 344)
        XCTAssertEqual(plan.timed.count, 5)
        XCTAssertTrue(plan.timed.allSatisfy { $0.isWrapped && $0.columnCount <= 2 && $0.height >= 44 })
        for block in plan.timed {
            XCTAssertGreaterThanOrEqual(block.horizontalFrame(canvasWidth: 344).width, 150)
        }
    }

    func testRoutinePatchClearDurationAndFetchTTLPolicy() throws {
        let patch = LAAOwnerRoutinePatchPayload(
            time: "",
            durationMinutes: nil,
            clearDurationMinutes: true
        )
        let data = try JSONEncoder().encode(patch)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["time"] as? String, "")
        XCTAssertTrue(json["durationMinutes"] is NSNull)

        let t0 = Date(timeIntervalSince1970: 1_797_000_000)
        XCTAssertFalse(LAATodayRoutineStore.shouldFetch(
            hasSnapshot: true, fetchedAt: t0, fetchedDate: "2026-12-17", todayISO: "2026-12-17",
            fetchedRevision: 2, bridgeRevision: 2, force: false, now: t0.addingTimeInterval(59)
        ))
        XCTAssertTrue(LAATodayRoutineStore.shouldFetch(
            hasSnapshot: true, fetchedAt: t0, fetchedDate: "2026-12-16", todayISO: "2026-12-17",
            fetchedRevision: 2, bridgeRevision: 2, force: false, now: t0.addingTimeInterval(10)
        ))
        XCTAssertTrue(LAATodayRoutineStore.shouldFetch(
            hasSnapshot: true, fetchedAt: t0, fetchedDate: "2026-12-17", todayISO: "2026-12-17",
            fetchedRevision: 2, bridgeRevision: 2, force: true, now: t0.addingTimeInterval(1)
        ))
    }

    func testRoutineCountLabelFollowsAppLanguage() {
        for (count, ja, en) in [(0, "0件", "0 routines"), (1, "1件", "1 routine"), (3, "3件", "3 routines")] {
            XCTAssertEqual(LAATodayRoutineAccessibility.countLabel(count, language: .localization("ja")), ja)
            XCTAssertEqual(LAATodayRoutineAccessibility.countLabel(count, language: .localization("en")), en)
        }
        for language in AppLanguage.selectable where language != .system {
            let text = LAATodayRoutineAccessibility.countLabel(2, language: language)
            XCTAssertFalse(text.isEmpty, "Empty routine count for \(language.rawValue)")
            XCTAssertFalse(text.contains("%lld"), "Unformatted placeholder in \(language.rawValue): \(text)")
        }
    }
}
#endif
