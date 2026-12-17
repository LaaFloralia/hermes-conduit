#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

@MainActor
final class LAADrivePrefetchLifecycleTests: XCTestCase {
    func testCancelPrefetchesClearsActivePrefetchTasks() {
        let cache = LAADriveStreamGrantCache(capacity: 4)
        XCTAssertEqual(cache.activePrefetchCount, 0)
        // Calling cancelPrefetches when empty is a safe no-op.
        cache.cancelPrefetches()
        XCTAssertEqual(cache.activePrefetchCount, 0)
    }

    func testCalendarModeRangesAreNonEmptyAcrossAllModes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let anchor = Date(timeIntervalSince1970: 1_797_465_600) // 2026-12-17T00:00:00Z

        for mode in LAACalendarMode.allCases {
            let span = mode.range(containing: anchor, calendar: calendar)
            XCTAssertGreaterThan(span.duration, 0, "range duration must be positive for \(mode)")
            let fetch = mode.fetchRange(containing: anchor, calendar: calendar)
            XCTAssertGreaterThan(fetch.duration, 0, "fetchRange duration must be positive for \(mode)")
        }
    }

    func testAllDayRangeNormalizesEndBeforeStart() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let start = Date(timeIntervalSince1970: 1_797_465_600)
        let earlierEnd = start.addingTimeInterval(-3_600)
        let normalized = LAACalendarDates.allDayRange(start: start, end: earlierEnd, calendar: calendar)
        XCTAssertTrue(normalized.start < normalized.end)
    }
}
#endif
