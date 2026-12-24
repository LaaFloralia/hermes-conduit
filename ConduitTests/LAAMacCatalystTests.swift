#if LAA_BUILD && targetEnvironment(macCatalyst)
import Combine
import Foundation
import LAAKit
import SwiftUI
import XCTest
import UIKit
@testable import Conduit

private final class ReviewerPollTestProtocol: URLProtocol {
    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    nonisolated(unsafe) static var replies: [Reply] = []
    nonisolated(unsafe) static var ifNoneMatchValues: [String?] = []
    nonisolated(unsafe) static var paths: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.paths.append("\(request.httpMethod ?? "GET") \(request.url!.path)")
        Self.ifNoneMatchValues.append(request.value(forHTTPHeaderField: "If-None-Match"))
        let reply = Self.replies.isEmpty
            ? Reply(status: 503, headers: [:], body: Data())
            : Self.replies.removeFirst()
        var headers = reply.headers
        if headers["Content-Type"] == nil { headers["Content-Type"] = "application/json" }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: request.url!,
                statusCode: reply.status,
                httpVersion: nil,
                headerFields: headers
            )!,
            cacheStoragePolicy: .notAllowed
        )
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class LAAMacCatalystTests: XCTestCase {
    // Window geometry, safe area and title bar are measured manually on Mac.
    func testWindowSizeConstants() {
        // The design sizes are Mac points; Catalyst draws one UIKit point at
        // about 0.77 of them.
        XCTAssertEqual(LAAMacWindow.initialWidth * LAAMacWindow.scale, 1280, accuracy: 2)
        XCTAssertEqual(LAAMacWindow.initialHeight * LAAMacWindow.scale, 820, accuracy: 2)
        XCTAssertEqual(LAAMacWindow.minimumWidth * LAAMacWindow.scale, 900, accuracy: 2)
        XCTAssertEqual(LAAMacWindow.minimumHeight * LAAMacWindow.scale, 600, accuracy: 2)
        XCTAssertGreaterThan(LAAMacWindow.initialWidth, LAAMacWindow.minimumWidth)
        XCTAssertGreaterThan(LAAMacWindow.initialHeight, LAAMacWindow.minimumHeight)
    }

    /// The sidebar's order and shortcuts, with Focus split out of Plan, Drive inside Astrantia, and Doc split to Freesia.
    func testSidebarSectionsMapToTabs() {
        XCTAssertEqual(LAAMacSection.allCases,
                       [.chats, .work, .today, .focus, .studio, .usage])
        XCTAssertEqual(LAAMacSection.allCases.map(\.shortcutNumber), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(Set(LAAMacSection.allCases.map(\.tab)),
                       Set(LAATab.allCases.filter { $0 != .source && $0 != .brain }))
        XCTAssertEqual(LAAMacSection.allCases.map(\.title),
                       ["Chat", "Work", "Plan", "Focus", "Astrantia", "Usage"])
        // The phone's five destinations are all reachable from the sidebar in matching order.
        XCTAssertEqual(Array(LAAMacSection.allCases.prefix(LAATab.destinations.count)).map(\.tab),
                       LAATab.destinations)
        XCTAssertTrue(Set(LAATab.destinations).isSubset(of: Set(LAAMacSection.allCases.map(\.tab))))
    }

    /// A widget or notification link opens the section it names; an unknown
    /// host opens nothing rather than guessing (brain/doc forward to Freesia).
    func testWidgetLinkHostsResolveToSections() {
        XCTAssertEqual(LAAMacSection(linkHost: "work"), .work)
        XCTAssertEqual(LAAMacSection(linkHost: "today"), .today)
        XCTAssertEqual(LAAMacSection(linkHost: "focus"), .focus)
        XCTAssertNil(LAAMacSection(linkHost: "brain"))
        XCTAssertEqual(LAAMacSection(linkHost: "assets"), .studio)
        XCTAssertEqual(LAAMacSection(linkHost: "drive"), .studio)
        XCTAssertNil(LAAMacSection(linkHost: "settings"))
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://today")!), .today)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://today/events/abc?calendar=primary")!), .today)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://today/payments")!), .today)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://today/routine")!), .today)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://today/goals")!), .focus)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://today/alignment?category=principle")!), .focus)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "hortensia://today/mind")!), .focus)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://focus")!), .focus)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "hortensia://focus/goals")!), .focus)
        XCTAssertEqual(LAAMacSection(linkURL: URL(string: "laa://focus/alignment/experience")!), .focus)
        XCTAssertNil(LAAMacSection(linkURL: URL(string: "https://today/goals")!))
        XCTAssertNil(LAAMacSection(linkURL: URL(string: "https://focus/goals")!))
        XCTAssertEqual(LAAMacShell.restoredSection(rawValue: "focus"), .focus)
        XCTAssertEqual(LAAMacShell.restoredSection(rawValue: "today"), .today)
        XCTAssertEqual(LAAMacShell.restoredSection(rawValue: "drive"), .studio)
        XCTAssertEqual(LAAMacShell.restoredSection(rawValue: "source"), .studio)
        XCTAssertEqual(LAAMacShell.restoredSection(rawValue: "brain"), .chats)
        XCTAssertEqual(LAAMacShell.restoredSection(rawValue: "doc"), .chats)
        XCTAssertEqual(LAAMacShell.restoredSection(rawValue: "usage"), .usage)
    }

    /// The split keeps the list readable and leaves the detail the rest.
    func testDesktopMetricsLeaveRoomForBothColumns() {
        XCTAssertGreaterThanOrEqual(LAADesktopMetrics.listMinWidth, 300)
        XCTAssertGreaterThan(LAADesktopMetrics.listIdealWidth, LAADesktopMetrics.listMinWidth)
        XCTAssertGreaterThan(LAADesktopMetrics.readingWidth, LAADesktopMetrics.documentWidth)
        // The smallest window still fits the narrowest list and a column of
        // readable text beside it.
        XCTAssertGreaterThan(LAAMacWindow.minimumWidth,
                             LAADesktopMetrics.listMinWidth + 1 + LAADesktopMetrics.gridItemMinWidth)
    }

    /// A list keeps its own width on a roomy window and gives way on a
    /// narrow one, never below the minimum: the 1280, 1024 and 900 pt
    /// windows' sections, sidebar aside.
    func testListColumnGivesWayOnNarrowWindows() {
        let ideal = LAADesktopMetrics.listIdealWidth
        XCTAssertEqual(LAADesktopMetrics.listWidth(ideal, available: 1412), ideal)
        XCTAssertEqual(LAADesktopMetrics.listWidth(ideal, available: 1080), LAADesktopMetrics.listMinWidth)
        XCTAssertEqual(LAADesktopMetrics.listWidth(ideal, available: 919), LAADesktopMetrics.listMinWidth)
        XCTAssertEqual(LAADesktopMetrics.listWidth(440, available: 2000), 440)
    }

    /// The detail column holds a conversation only while one is open and the
    /// list hasn't been returned to; otherwise it explains what to do.
    func testFitCentersWithinEachDisplayAndCapsPhysicalSize() {
        for visible in [CGRect(x: -1600, y: 52, width: 1600, height: 900),
                        CGRect(x: 0, y: 28, width: 1280, height: 716),
                        CGRect(x: 0, y: 32, width: 2560, height: 1400)] {
            let frame = LAAMacWindow.comfortableFrame(in: visible)
            XCTAssertTrue(visible.contains(frame))
            XCTAssertEqual(frame.midX, visible.midX, accuracy: 1)
            XCTAssertEqual(frame.midY, visible.midY, accuracy: 1)
            XCTAssertLessThanOrEqual(frame.width, 1440)
            XCTAssertLessThanOrEqual(frame.height, 900)
        }
    }

    func testChatDetailResolvesFromShownAndOpen() {
        XCTAssertEqual(LAAMacChatDetail.resolve(shown: true, hasConversation: true), .conversation)
        XCTAssertEqual(LAAMacChatDetail.resolve(shown: true, hasConversation: false), .empty)
        XCTAssertEqual(LAAMacChatDetail.resolve(shown: false, hasConversation: true), .empty)
        XCTAssertEqual(LAAMacChatDetail.resolve(shown: false, hasConversation: false), .empty)
    }

    /// The list marks the row whose conversation is open, and marks no person
    /// row while a group room is open.
    func testChatListSelectionMarksOneRow() {
        let person = LAAChatsListSelection(profile: "laa-monet", roomID: nil)
        XCTAssertFalse(person.isEmpty)
        XCTAssertEqual(person.profile, "laa-monet")
        XCTAssertNil(person.roomID)
        let room = LAAChatsListSelection(profile: nil, roomID: "room-1")
        XCTAssertEqual(room.roomID, "room-1")
        XCTAssertNil(room.profile)
        XCTAssertTrue(LAAChatsListSelection().isEmpty)
    }

    func testInAppVoiceCanStartWithoutSystemCall() async {
        XCTAssertFalse(HermesNativeCalls.ringingBuilt)
        let host = VoicePlacedCallHost(
            isSettingOn: { true }, isVoiceRunning: { false }, displayName: { "Test" },
            endVoice: {}, voiceMuted: { nil }, setVoiceMuted: { _ in },
            setCallActive: { _ in }, runsElsewhere: { false }
        )
        let calls = VoicePlacedCalls(callKit: HermesNativeCalls.shared, host: host)
        let start = await calls.prepareForVoiceStart()
        XCTAssertEqual(start, .withoutCall)
        XCTAssertTrue(calls.canStartVoice(start))
    }

    func testLiveActivityRequestsAreInert() {
        let activities = LiveTurnActivities.shared
        activities.turnStarted(sessionIDs: ["s1"], primaryID: "s1", title: "Test", profile: "p1")
        XCTAssertFalse(activities.reconcile(liveSessionIDs: ["s1"], profile: "p1", dashboardID: nil))
        XCTAssertEqual(LiveTurnActivities.sessionIDs(linkedTo: "s1", profile: "p1", dashboardID: nil), [])
    }

    /// The Mac month grid fills wide detail panes without a prose-width cap,
    /// grows cell heights proportionally, and falls back to compact counts on narrow panes.
    func testTodayMonthGridMetricsScaleAcrossDesktopWidths() {
        // 2560x1356 Mac window detail pane (~2003x1310 Mac pt -> ~2601x1700 UIKit pt).
        let wide = LAATodayMonthLayout.metrics(for: CGSize(width: 2601, height: 1700))
        XCTAssertEqual(wide.horizontalPadding, LAASpacing.x8)
        XCTAssertEqual(wide.gridWidth, 2601 - LAASpacing.x8 * 2, accuracy: 0.5)
        XCTAssertGreaterThan(wide.gridWidth, LAADesktopMetrics.readingWidth * 2)
        XCTAssertGreaterThan(wide.cellHeight, 200)
        XCTAssertEqual(wide.visibleEventSlots, LAATodayMonthLayout.maximumEventTitles)

        // Default 1280x820 Mac window detail pane (~935x1000 UIKit pt).
        let standard = LAATodayMonthLayout.metrics(for: CGSize(width: 935, height: 1000))
        XCTAssertEqual(standard.horizontalPadding, LAASpacing.x5)
        XCTAssertGreaterThanOrEqual(standard.columnWidth, LAATodayMonthLayout.minimumEventListCellWidth)
        XCTAssertGreaterThan(standard.visibleEventSlots, 0)

        // Minimum 900x600 Mac window detail pane (~588x720 UIKit pt).
        let narrow = LAATodayMonthLayout.metrics(for: CGSize(width: 588, height: 720))
        XCTAssertEqual(narrow.visibleEventSlots, 0)
        XCTAssertGreaterThanOrEqual(narrow.cellHeight, LAATodayMonthLayout.minimumCellHeight)

        // Zero size before layout settles produces safe non-negative metrics.
        let zero = LAATodayMonthLayout.metrics(for: .zero)
        XCTAssertEqual(zero.gridWidth, 0)
        XCTAssertEqual(zero.cellHeight, LAATodayMonthLayout.minimumCellHeight)
        XCTAssertEqual(zero.visibleEventSlots, 0)
    }

    func testTodayMonthVoiceOverEventCountsFollowAppLanguage() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let day = try XCTUnwrap(LAADateText.calendarDate("2026-12-21", timeZone: tokyo))

        // LAADateText persistence and Japanese format remain unchanged.
        XCTAssertEqual(LAADateText.string(day, .dateFile, timeZone: tokyo), "2026-12-21")
        XCTAssertEqual(LAADateText.string(day, .day, timeZone: tokyo), "12月21日（月）")

        let enDate = LAATodayMonthAccessibility.dayDateLabel(day, language: .localization("en"), timeZone: tokyo)
        XCTAssertFalse(enDate.contains("月"), "Expected English date label, got: \(enDate)")
        XCTAssertTrue(enDate.contains("Dec"), "Expected English month in date label, got: \(enDate)")
        XCTAssertTrue(enDate.contains("21"), "Expected day 21 in date label, got: \(enDate)")

        for (count, ja, en) in [(0, "0件", "0 events"), (1, "1件", "1 event"), (2, "2件", "2 events")] {
            XCTAssertEqual(
                LAATodayMonthAccessibility.dayLabel(day, eventCount: count, language: .localization("ja"), timeZone: tokyo),
                "12月21日（月） · " + ja
            )
            XCTAssertEqual(
                LAATodayMonthAccessibility.dayLabel(day, eventCount: count, language: .localization("en"), timeZone: tokyo),
                enDate + " · " + en
            )
        }

        // Date boundary preserves supplied timeZone (2026-12-14T16:00:00Z = Dec 15 JST / Dec 14 UTC).
        let boundary = Date(timeIntervalSince1970: 1_797_264_000)
        XCTAssertEqual(LAADateText.string(boundary, .dateFile, timeZone: tokyo), "2026-12-15")
        XCTAssertEqual(LAADateText.string(boundary, .dateFile, timeZone: utc), "2026-12-14")
        XCTAssertTrue(LAATodayMonthAccessibility.dayLabel(boundary, eventCount: 1, language: .localization("en"), timeZone: tokyo).contains("15"))
        XCTAssertTrue(LAATodayMonthAccessibility.dayLabel(boundary, eventCount: 1, language: .localization("en"), timeZone: utc).contains("14"))

        // Overflow indicators (with and without inline titles) and excluded-event notices.
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 0, language: .localization("ja")), "")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 0, language: .localization("en")), "")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 1, language: .localization("ja")), "+1件")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 1, language: .localization("en")), "+1 more")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 3, language: .localization("ja")), "+3件")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 3, language: .localization("en")), "+3 more")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 0, overflow: 1, language: .localization("ja")), "1件")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 0, overflow: 1, language: .localization("en")), "1 event")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 0, overflow: 3, language: .localization("ja")), "3件")
        XCTAssertEqual(LAATodayMonthAccessibility.overflowLabel(shown: 0, overflow: 3, language: .localization("en")), "3 events")

        XCTAssertEqual(LAATodayMonthAccessibility.skippedEventsNotice(count: 0, language: .localization("ja")), "")
        XCTAssertEqual(LAATodayMonthAccessibility.skippedEventsNotice(count: 0, language: .localization("en")), "")
        XCTAssertEqual(LAATodayMonthAccessibility.skippedEventsNotice(count: 1, language: .localization("ja")), "読み取れない予定を1件除外しました。")
        XCTAssertEqual(LAATodayMonthAccessibility.skippedEventsNotice(count: 1, language: .localization("en")), "Excluded 1 unreadable event.")
        XCTAssertEqual(LAATodayMonthAccessibility.skippedEventsNotice(count: 2, language: .localization("ja")), "読み取れない予定を2件除外しました。")
        XCTAssertEqual(LAATodayMonthAccessibility.skippedEventsNotice(count: 2, language: .localization("en")), "Excluded 2 unreadable events.")

        // Sunday-first Today month weekday headers and full VoiceOver weekday labels.
        XCTAssertEqual(LAATodayMonthAccessibility.weekdaySymbols(language: .localization("ja")), ["日", "月", "火", "水", "木", "金", "土"])
        XCTAssertEqual(LAATodayMonthAccessibility.weekdaySymbols(language: .localization("en")), ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"])
        XCTAssertEqual(LAATodayMonthAccessibility.weekdayAccessibilitySymbols(language: .localization("ja")), ["日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"])
        XCTAssertEqual(LAATodayMonthAccessibility.weekdayAccessibilitySymbols(language: .localization("en")), ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"])

        // Monday-first Today Payments weekday headers and full VoiceOver labels (matching mondayFirstOffset 0 = Mon..6 = Sun).
        XCTAssertEqual(LAATodayPaymentsAccessibility.weekdaySymbols(language: .localization("ja")), ["月", "火", "水", "木", "金", "土", "日"])
        XCTAssertEqual(LAATodayPaymentsAccessibility.weekdaySymbols(language: .localization("en")), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(LAATodayPaymentsAccessibility.weekdayAccessibilitySymbols(language: .localization("ja")), ["月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日", "日曜日"])
        XCTAssertEqual(LAATodayPaymentsAccessibility.weekdayAccessibilitySymbols(language: .localization("en")), ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"])
        // Dec 21, 2026 is Monday -> offset 0 for week starting Dec 21, 2026.
        XCTAssertEqual(LAATodayPaymentsEngine.mondayFirstOffset(year: 2026, month: 12), 1) // Dec 1, 2026 is Tuesday
        XCTAssertEqual(LAATodayPaymentsEngine.weekdayLabel(year: 2026, month: 12, day: 21, language: .localization("ja")), "月曜")
        XCTAssertEqual(LAATodayPaymentsEngine.weekdayLabel(year: 2026, month: 12, day: 21, language: .localization("en")), "Mon")

        // Today header, year overview, desktop month heading, and Payments period heading.
        let weekStart = try XCTUnwrap(LAADateText.calendarDate("2026-12-20", timeZone: tokyo))
        let weekEnd = try XCTUnwrap(LAADateText.calendarDate("2026-12-26", timeZone: tokyo))
        let crossStart = try XCTUnwrap(LAADateText.calendarDate("2026-11-29", timeZone: tokyo))
        let crossEnd = try XCTUnwrap(LAADateText.calendarDate("2026-12-05", timeZone: tokyo))

        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .day, selectedDate: day, weekDays: [weekStart, weekEnd], language: .localization("ja"), timeZone: tokyo), "12月21日")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .day, selectedDate: day, weekDays: [weekStart, weekEnd], language: .localization("en"), timeZone: tokyo), "Dec 21")
        XCTAssertEqual(LAATodayMonthAccessibility.headerSecondarySubtitle(mode: .day, selectedDate: day, language: .localization("ja"), timeZone: tokyo), "2026年 · 月曜日")
        XCTAssertEqual(LAATodayMonthAccessibility.headerSecondarySubtitle(mode: .day, selectedDate: day, language: .localization("en"), timeZone: tokyo), "2026 · Monday")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .week, selectedDate: day, weekDays: [weekStart, weekEnd], language: .localization("ja"), timeZone: tokyo), "12月20日 – 26日")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .week, selectedDate: day, weekDays: [weekStart, weekEnd], language: .localization("en"), timeZone: tokyo), "Dec 20 – 26")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .week, selectedDate: crossEnd, weekDays: [crossStart, crossEnd], language: .localization("ja"), timeZone: tokyo), "11/29 – 12/5")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .week, selectedDate: crossEnd, weekDays: [crossStart, crossEnd], language: .localization("en"), timeZone: tokyo), "Nov 29 – Dec 5")
        XCTAssertEqual(LAATodayMonthAccessibility.headerSecondarySubtitle(mode: .week, selectedDate: day, language: .localization("ja"), timeZone: tokyo), "2026年")
        XCTAssertEqual(LAATodayMonthAccessibility.headerSecondarySubtitle(mode: .week, selectedDate: day, language: .localization("en"), timeZone: tokyo), "2026")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .month, selectedDate: day, weekDays: [], language: .localization("ja"), timeZone: tokyo), "2026年12月")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .month, selectedDate: day, weekDays: [], language: .localization("en"), timeZone: tokyo), "Dec 2026")
        XCTAssertNil(LAATodayMonthAccessibility.headerSecondarySubtitle(mode: .month, selectedDate: day, language: .localization("en"), timeZone: tokyo))
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .year, selectedDate: day, weekDays: [], language: .localization("ja"), timeZone: tokyo), "2026年")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .year, selectedDate: day, weekDays: [], language: .localization("en"), timeZone: tokyo), "2026")

        XCTAssertEqual(LAATodayMonthAccessibility.monthTitle(month: 12, language: .localization("ja"), style: .abbreviated), "12月")
        XCTAssertEqual(LAATodayMonthAccessibility.monthTitle(month: 12, language: .localization("en"), style: .abbreviated), "Dec")
        XCTAssertEqual(LAATodayMonthAccessibility.yearMonthTitle(year: 2026, month: 12, language: .localization("ja")), "2026年12月")
        XCTAssertEqual(LAATodayMonthAccessibility.yearMonthTitle(year: 2026, month: 12, language: .localization("en")), "December 2026")
        XCTAssertEqual(LAATodayPaymentsAccessibility.periodTitle(year: 2026, month: 12, showAnnual: false, language: .localization("ja")), "12月")
        XCTAssertEqual(LAATodayPaymentsAccessibility.periodTitle(year: 2026, month: 12, showAnnual: false, language: .localization("en")), "December")
        XCTAssertEqual(LAATodayPaymentsAccessibility.periodTitle(year: 2026, month: 12, showAnnual: true, language: .localization("ja")), "2026年")
        XCTAssertEqual(LAATodayPaymentsAccessibility.periodTitle(year: 2026, month: 12, showAnnual: true, language: .localization("en")), "2026")

        XCTAssertEqual(LAATodayMonthAccessibility.todayDayLabel(day, language: .localization("ja"), timeZone: tokyo), "12月21日（月）・今日")
        XCTAssertEqual(LAATodayMonthAccessibility.todayDayLabel(day, language: .localization("en"), timeZone: tokyo), enDate + ", Today")
        XCTAssertEqual(LAATodayTimelineMetrics.compactWeekdayTitle(day, language: .localization("ja"), timeZone: tokyo), "月")
        XCTAssertEqual(LAATodayTimelineMetrics.compactWeekdayTitle(day, language: .localization("en"), timeZone: tokyo), "Mon")

        // Compact 440pt iPhone 16 Pro Max month grid column width (7 columns, 2pt spacing, 16pt side margins):
        // verify JA/EN weekday labels and +N overflow labels fit without clipping under minimumScaleFactor(0.75).
        let compactColumnWidth: CGFloat = (440.0 - 32.0 - 12.0) / 7.0
        let noteFont = UIFont.systemFont(ofSize: LAACanvas.iphone.label, weight: .regular)
        let scaledFloor: CGFloat = 0.75
        let compactSamples =
            LAATodayMonthAccessibility.weekdaySymbols(language: .localization("ja")) +
            LAATodayMonthAccessibility.weekdaySymbols(language: .localization("en")) +
            LAATodayPaymentsAccessibility.weekdaySymbols(language: .localization("ja")) +
            LAATodayPaymentsAccessibility.weekdaySymbols(language: .localization("en")) +
            [
                LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 1, language: .localization("ja")),
                LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 1, language: .localization("en")),
                LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 12, language: .localization("ja")),
                LAATodayMonthAccessibility.overflowLabel(shown: 2, overflow: 12, language: .localization("en")),
            ]
        for sample in compactSamples {
            let measured = (sample as NSString).size(withAttributes: [.font: noteFont]).width
            XCTAssertLessThanOrEqual(
                measured * scaledFloor,
                compactColumnWidth,
                "Compact label '\(sample)' (\(measured)pt) exceeds 440pt 7-column width (\(compactColumnWidth)pt) even at \(scaledFloor)x"
            )
            print("COMPACT_WIDTH[\(sample)]=\(String(format: "%.2f", measured))pt/col=\(String(format: "%.2f", compactColumnWidth))pt")
        }

        // Every shipped AppLanguage resolves formatted strings without raw placeholders.
        for language in AppLanguage.selectable where language != .system {
            let dayText = LAATodayMonthAccessibility.dayLabel(day, eventCount: 2, language: language, timeZone: tokyo)
            let plusText = LAATodayMonthAccessibility.overflowLabel(shown: 1, overflow: 2, language: language)
            let noticeText = LAATodayMonthAccessibility.skippedEventsNotice(count: 2, language: language)
            let headerMonth = LAATodayMonthAccessibility.yearMonthTitle(day, language: language, timeZone: tokyo)
            let headerYear = LAATodayMonthAccessibility.yearTitle(2026, language: language)
            let shortMonth = LAATodayMonthAccessibility.monthTitle(month: 12, language: language, style: .abbreviated)
            let sundayWeek = LAATodayMonthAccessibility.weekdaySymbols(language: language)
            let mondayWeek = LAATodayPaymentsAccessibility.weekdaySymbols(language: language)
            XCTAssertEqual(sundayWeek.count, 7, "Expected 7 Sunday-first weekdays for \(language.rawValue)")
            XCTAssertEqual(mondayWeek.count, 7, "Expected 7 Monday-first weekdays for \(language.rawValue)")
            XCTAssertEqual(mondayWeek.first, sundayWeek[1], "Payments weekday row must start on Monday for \(language.rawValue)")
            XCTAssertEqual(mondayWeek.last, sundayWeek[0], "Payments weekday row must end on Sunday for \(language.rawValue)")
            for value in [dayText, plusText, noticeText, headerMonth, headerYear, shortMonth] + sundayWeek + mondayWeek {
                XCTAssertFalse(value.isEmpty, "Empty localization for \(language.rawValue)")
                XCTAssertFalse(value.contains("%lld"), "Unformatted placeholder in \(language.rawValue): \(value)")
                XCTAssertFalse(value.contains("%@"), "Unformatted placeholder in \(language.rawValue): \(value)")
            }
        }
    }

    func testTodayMonthDisplayedEventsNeverShowsOrphanOverflow() {
        XCTAssertEqual(LAATodayMonthLayout.displayedEvents(total: 0, slots: 4).shown, 0)
        XCTAssertEqual(LAATodayMonthLayout.displayedEvents(total: 0, slots: 4).overflow, 0)

        let compact = LAATodayMonthLayout.displayedEvents(total: 3, slots: 0)
        XCTAssertEqual(compact.shown, 0)
        XCTAssertEqual(compact.overflow, 3)

        let oneSlotOneEvent = LAATodayMonthLayout.displayedEvents(total: 1, slots: 1)
        XCTAssertEqual(oneSlotOneEvent.shown, 1)
        XCTAssertEqual(oneSlotOneEvent.overflow, 0)

        let oneSlotTwoEvents = LAATodayMonthLayout.displayedEvents(total: 2, slots: 1)
        XCTAssertEqual(oneSlotTwoEvents.shown, 0)
        XCTAssertEqual(oneSlotTwoEvents.overflow, 2)

        let exact = LAATodayMonthLayout.displayedEvents(total: 3, slots: 3)
        XCTAssertEqual(exact.shown, 3)
        XCTAssertEqual(exact.overflow, 0)

        let overflow = LAATodayMonthLayout.displayedEvents(total: 6, slots: 4)
        XCTAssertEqual(overflow.shown, 3)
        XCTAssertEqual(overflow.overflow, 3)
    }

    func testTodayMonthEventsByDayBucketsMultiDayAndSingleDayEvents() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        let day1 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 28)))
        let day2 = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: day1))
        let day3 = try XCTUnwrap(cal.date(byAdding: .day, value: 2, to: day1))
        let single = LAACalendarEvent(
            id: "e1", title: "Review",
            start: day1.addingTimeInterval(10 * 3600),
            end: day1.addingTimeInterval(11 * 3600),
            allDay: false, location: nil
        )
        let multi = LAACalendarEvent(
            id: "e2", title: "Offsite",
            start: day1, end: day3, allDay: true, location: nil
        )
        let buckets = LAATodayMonthLayout.eventsByDay([single, multi], days: [day1, day2, day3], calendar: cal)
        XCTAssertEqual(buckets[day1]?.map(\.id), ["e1", "e2"])
        XCTAssertEqual(buckets[day2]?.map(\.id), ["e2"])
        XCTAssertNil(buckets[day3])
    }

    func testSidebarWorkBadgeMatchesTabBarRules() {
        XCTAssertNil(LAAMacSidebarBadge.label(for: .work, decisionCount: 0))
        XCTAssertNil(LAAMacSidebarBadge.label(for: .work, decisionCount: -2))
        XCTAssertEqual(LAAMacSidebarBadge.label(for: .work, decisionCount: 1), "1")
        XCTAssertEqual(LAAMacSidebarBadge.label(for: .work, decisionCount: 99), "99")
        XCTAssertEqual(LAAMacSidebarBadge.label(for: .work, decisionCount: 100), "99+")
        for section in LAAMacSection.allCases where section != .work {
            XCTAssertNil(LAAMacSidebarBadge.label(for: section, decisionCount: 7),
                         "only Work should carry the decision badge")
        }
        XCTAssertEqual(LAAMacSidebarBadge.tooltip(for: .chats), "Chat (⌘1)")
        XCTAssertEqual(LAAMacSidebarBadge.tooltip(for: .work), "Work (⌘2)")
        XCTAssertEqual(LAAMacSidebarBadge.tooltip(for: .today), "Plan (⌘3)")
        XCTAssertEqual(LAAMacSidebarBadge.tooltip(for: .focus), "Focus (⌘4)")
        XCTAssertEqual(LAAMacSidebarBadge.tooltip(for: .studio), "Astrantia (⌘5)")
        XCTAssertEqual(LAAMacSidebarBadge.tooltip(for: .usage), "Usage (⌘6)")
    }

    func testSidebarConnectionUsesShapesAndSemanticTones() {
        let connected = LAAMacSidebarConnection.resolve(bridgeStatus: .paired, isConnected: true, isConnecting: false)
        XCTAssertEqual(connected, LAAMacSidebarConnection(text: LAACopy.macConnected, mark: "●", tone: .positive))

        let checking = LAAMacSidebarConnection.resolve(bridgeStatus: .paired, isConnected: false, isConnecting: true)
        XCTAssertEqual(checking, LAAMacSidebarConnection(text: LAACopy.macChecking, mark: "○", tone: .muted))

        let offline = LAAMacSidebarConnection.resolve(bridgeStatus: .paired, isConnected: false, isConnecting: false)
        XCTAssertEqual(offline, LAAMacSidebarConnection(text: LAACopy.macOffline, mark: "▲", tone: .caution))

        let unpaired = LAAMacSidebarConnection.resolve(bridgeStatus: .unpaired, isConnected: false, isConnecting: false)
        XCTAssertEqual(unpaired, LAAMacSidebarConnection(text: LAACopy.macNotPaired, mark: "○", tone: .muted))

        let revoked = LAAMacSidebarConnection.resolve(bridgeStatus: .revoked, isConnected: true, isConnecting: false)
        XCTAssertEqual(revoked, LAAMacSidebarConnection(text: LAACopy.macRePairRequired, mark: "▲", tone: .caution))

        let unauthorized = LAAMacSidebarConnection.resolve(bridgeStatus: .unauthorized, isConnected: false, isConnecting: false)
        XCTAssertEqual(unauthorized, LAAMacSidebarConnection(text: LAACopy.macRePairRequired, mark: "▲", tone: .caution))

        let keychain = LAAMacSidebarConnection.resolve(bridgeStatus: .keychainError, isConnected: false, isConnecting: false)
        XCTAssertEqual(keychain, LAAMacSidebarConnection(text: LAACopy.macKeychainError, mark: "▲", tone: .caution))
    }

    func testSidebarOmitsRedundantBrandHeadingAndUsesCleanTopPadding() {
        XCTAssertFalse(LAAMacSidebar.showsBrandHeading)
        XCTAssertEqual(LAAMacSidebar.listTopPadding, LAASpacing.x3)
    }

    func testSidebarMonetCompanionAppearsOnlyOutsideChats() {
        XCTAssertEqual(LAAMacSidebarCompanion.staff, .monet)
        XCTAssertEqual(LAAMacSidebarCompanion.profile, "laa-monet")
        XCTAssertEqual(LAAStaff(profile: LAAMacSidebarCompanion.profile), .monet)
        XCTAssertFalse(LAAMacSidebarCompanion.shows(for: .chats))
        for section in LAAMacSection.allCases where section != .chats {
            XCTAssertTrue(LAAMacSidebarCompanion.shows(for: section),
                          "Monet sidebar companion should guide non-Chat section \(section.rawValue)")
        }
    }

    /// BUS-596: `LAASettingsAction` must stay `Equatable`-equal across parent
    /// re-renders when backed by the same box while dispatching the latest
    /// closure, so `EnvironmentValues` updates do not loop on Mac Catalyst.
    func testSettingsActionEqualityIsStableAcrossClosureUpdates() {
        var calls: [Int] = []
        let box = LAASettingsAction.Box { calls.append(1) }
        let first = LAASettingsAction(box: box)
        first()

        box.action = { calls.append(2) }
        let second = LAASettingsAction(box: box)
        second()

        XCTAssertEqual(first, second)
        XCTAssertEqual(calls, [1, 2])
        XCTAssertNotEqual(first, LAASettingsAction {})
    }

    /// BUS-596: `LAAMacSectionCommands` must only compare unequal when menu
    /// titles, shortcuts or enabled flags change — never because fresh closures
    /// were constructed on re-render.
    func testMacSectionCommandsEqualityTracksMetadataNotClosures() {
        var calls: [String] = []
        let handlers = LAAMacSectionCommands.Handlers()
        let rawFirst = LAAMacSectionCommands(
            newTitle: "New Chat", canCreate: true, create: { calls.append("c1") },
            canSearch: true, focusSearch: { calls.append("s1") },
            canReload: false, reload: { calls.append("r1") }
        )
        handlers.create = rawFirst.handlers.create
        handlers.focusSearch = rawFirst.handlers.focusSearch
        handlers.reload = rawFirst.handlers.reload
        let first = LAAMacSectionCommands(copying: rawFirst, handlers: handlers)

        let rawSecond = LAAMacSectionCommands(
            newTitle: "New Chat", canCreate: true, create: { calls.append("c2") },
            canSearch: true, focusSearch: { calls.append("s2") },
            canReload: false, reload: { calls.append("r2") }
        )
        handlers.create = rawSecond.handlers.create
        handlers.focusSearch = rawSecond.handlers.focusSearch
        handlers.reload = rawSecond.handlers.reload
        let second = LAAMacSectionCommands(copying: rawSecond, handlers: handlers)

        XCTAssertEqual(first, second)
        first.create()
        first.focusSearch()
        first.reload()
        XCTAssertEqual(calls, ["c2", "s2", "r2"])

        var renamed = rawSecond
        renamed.newTitle = "New Note"
        XCTAssertNotEqual(first, LAAMacSectionCommands(copying: renamed, handlers: handlers))

        var searchDisabled = rawSecond
        searchDisabled.canSearch = false
        XCTAssertNotEqual(first, LAAMacSectionCommands(copying: searchDisabled, handlers: handlers))
    }

    /// BUS-596: `LAAWorkPaneCommands` uses the same `Equatable` + stable
    /// handler-box contract for `.focusedSceneValue(\.laaWorkPaneCommands, _)`.
    func testWorkPaneCommandsEqualityTracksMetadataNotClosures() {
        var events: [String] = []
        let handlers = LAAWorkPaneCommands.Handlers()
        let rawFirst = LAAWorkPaneCommands(
            canSplitRight: true, canSplitDown: true, canClose: true, many: false, zoomed: false,
            split: { _ in events.append("split1") }, close: { events.append("close1") },
            next: { events.append("next1") }, previous: { events.append("prev1") },
            focus: { _ in events.append("focus1") }, toggleZoom: { events.append("zoom1") },
            equalize: { events.append("eq1") }
        )
        handlers.split = rawFirst.handlers.split
        handlers.close = rawFirst.handlers.close
        handlers.next = rawFirst.handlers.next
        handlers.previous = rawFirst.handlers.previous
        handlers.focus = rawFirst.handlers.focus
        handlers.toggleZoom = rawFirst.handlers.toggleZoom
        handlers.equalize = rawFirst.handlers.equalize
        let first = LAAWorkPaneCommands(copying: rawFirst, handlers: handlers)

        let rawSecond = LAAWorkPaneCommands(
            canSplitRight: true, canSplitDown: true, canClose: true, many: false, zoomed: false,
            split: { _ in events.append("split2") }, close: { events.append("close2") },
            next: { events.append("next2") }, previous: { events.append("prev2") },
            focus: { _ in events.append("focus2") }, toggleZoom: { events.append("zoom2") },
            equalize: { events.append("eq2") }
        )
        handlers.split = rawSecond.handlers.split
        handlers.close = rawSecond.handlers.close
        let second = LAAWorkPaneCommands(copying: rawSecond, handlers: handlers)

        XCTAssertEqual(first, second)
        first.split(.trailing)
        first.close()
        XCTAssertEqual(events, ["split2", "close2"])

        var zoomed = rawSecond
        zoomed.zoomed = true
        XCTAssertNotEqual(first, LAAWorkPaneCommands(copying: zoomed, handlers: handlers))
    }

    func testSpotlightSyncGateDefersColdLaunchAndCoalescesFocusChurn() {
        var gate = LAAMacSpotlightSyncGate()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertNil(gate.plan(active: false, bridgeRevision: 0, rosterCount: 0, sessionCount: 0, now: t0))
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 0, rosterCount: 0, sessionCount: 0, now: t0),
            .init(delaySeconds: LAAMacSpotlightSyncGate.initialLaunchDelay)
        )

        gate.markSynced(bridgeRevision: 1, rosterCount: 8, sessionCount: 12, now: t0)

        // Focus switch (.inactive -> .active) with unchanged stamp stays suppressed until idleRefreshInterval.
        XCTAssertNil(gate.plan(active: true, bridgeRevision: 1, rosterCount: 8, sessionCount: 12, now: t0.addingTimeInterval(30)))
        XCTAssertNil(gate.plan(active: true, bridgeRevision: 1, rosterCount: 8, sessionCount: 12, now: t0.addingTimeInterval(119)))
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 1, rosterCount: 8, sessionCount: 12, now: t0.addingTimeInterval(120)),
            .init(delaySeconds: LAAMacSpotlightSyncGate.bridgeRevisionDebounce)
        )

        // Bridge revision change bypasses cooldown with a short debounce.
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 2, rosterCount: 8, sessionCount: 12, now: t0.addingTimeInterval(5)),
            .init(delaySeconds: LAAMacSpotlightSyncGate.bridgeRevisionDebounce)
        )

        // Session count change within cooldown coalesces to remaining cooldown; after cooldown uses countChangeDebounce.
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 1, rosterCount: 8, sessionCount: 13, now: t0.addingTimeInterval(10)),
            .init(delaySeconds: 20)
        )
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 1, rosterCount: 8, sessionCount: 13, now: t0.addingTimeInterval(35)),
            .init(delaySeconds: LAAMacSpotlightSyncGate.countChangeDebounce)
        )
    }

    @MainActor
    func testAppActivityPausesWhenUnfocusedHiddenOrOccludedAndResumesWhenVisible() {
        let center = NotificationCenter()
        let activity = LAAAppActivity(notificationCenter: center, initialActive: true)
        XCTAssertTrue(activity.isVisibleActive)

        activity.handleResignActive()
        XCTAssertFalse(activity.isVisibleActive)

        activity.handleBecomeActive()
        XCTAssertTrue(activity.isVisibleActive)

        activity.handleHide()
        XCTAssertFalse(activity.isVisibleActive)

        activity.handleUnhide()
        XCTAssertTrue(activity.isVisibleActive)

        let w1 = NSObject()
        let w2 = NSObject()
        activity.updateWindowVisibility(id: ObjectIdentifier(w1), visible: false)
        XCTAssertFalse(activity.isVisibleActive, "Single occluded window pauses Catalyst animations/video")

        activity.updateWindowVisibility(id: ObjectIdentifier(w2), visible: true)
        XCTAssertTrue(activity.isVisibleActive, "Any visible window resumes animations/video")

        activity.removeTrackedWindow(id: ObjectIdentifier(w2))
        XCTAssertFalse(activity.isVisibleActive, "Closing the last visible window while another is occluded pauses")

        activity.removeTrackedWindow(id: ObjectIdentifier(w1))
        XCTAssertTrue(activity.isVisibleActive, "No occluded windows remain")

        // On screen means visible, focused or not: reads keep a list beside
        // another app current, and stop only when nothing can be seen.
        var state = LAAAppActivityState(appActive: false)
        XCTAssertFalse(state.isVisibleActive)
        XCTAssertTrue(state.isOnScreen, "Unfocused but visible stays on screen")
        state.windowOccluded = true
        XCTAssertFalse(state.isOnScreen)
        state = LAAAppActivityState(appActive: true, appHidden: true)
        XCTAssertFalse(state.isOnScreen)

        XCTAssertGreaterThanOrEqual(LAAShimmerTextModifier.standardFrameInterval, 1.0 / 30.0)
        XCTAssertGreaterThanOrEqual(LAAShimmerTextModifier.lowPowerFrameInterval, LAAShimmerTextModifier.standardFrameInterval)
    }

    private final class OffScreenReads {
        var probes = 0
        var loads = 0
    }

    /// A hidden Mac app (or every window covered) reads neither the live
    /// registry nor the catalog, even for `sessions.changed`; the held change
    /// is read as soon as a window shows again (2026-12-10 Mac mini profile:
    /// a fully covered window re-read 1,487 rows every ~5 s).
    func testOffScreenMacWindowPausesChatListReadsAndCatchesUpOnReturn() async {
        // Suspend live AppKit/UIKit observers and deferred AppKit syncs on
        // LAAAppActivity.shared so the Catalyst test host's occluded window
        // cannot overwrite `trackedWindowsVisible` / `windowOccluded` mid-await.
        let activity = LAAAppActivity.shared
        activity.beginTestingIsolation(appActive: true, appHidden: false, windowOccluded: false)
        defer { activity.endTestingIsolation() }

        let suite = "LAAMacCatalystTests.offScreen.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let reads = OffScreenReads()
        let appState = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            sessionCatalogLoader: { _ in
                reads.loads += 1
                return []
            },
            chatResumeLifecycleOperations: ChatResumeLifecycleOperations(
                probeActiveSessions: { _ in
                    reads.probes += 1
                    return []
                }
            )
        )
        appState.client = HermesClient(
            connection: HermesConnection(baseUrl: "https://hermes.test", ticket: "ticket"),
            profile: "default"
        )
        appState.isConnected = true
        let now = Date(timeIntervalSince1970: 2_000_000)
        appState.chatSyncNow = { now }
        appState.deviceConditions = { DeviceConditions() }

        activity.handleHide()
        appState.laaMacOnScreenChanged(false)
        XCTAssertFalse(appState.laaMacWindowOnScreen)
        await appState.chatListPollTick()
        appState.handleStreamEvent(.sessionsChanged)
        appState.chatListBecameActive()
        await appState.openChatSyncTick()
        await appState.leaveCatalogRefreshTask?.value
        XCTAssertEqual(reads.probes, 0, "No registry read while no window shows")
        XCTAssertEqual(reads.loads, 0, "No catalog read while no window shows")

        activity.handleUnhide()
        // Stray AppKit sync while isolated must not clobber synthetic on-screen state.
        activity.syncFromAppKit()
        XCTAssertTrue(appState.laaMacWindowOnScreen)
        appState.laaMacOnScreenChanged(true)
        await appState.leaveCatalogRefreshTask?.value
        XCTAssertEqual(reads.loads, 1, "The held sessions.changed is read on return")

        await appState.chatListPollTick()
        XCTAssertEqual(reads.probes, 1, "The list's poll reads the registry again")

        // Occluding every window pauses polling again; uncovering resumes it.
        let windowToken = NSObject()
        activity.updateWindowVisibility(id: ObjectIdentifier(windowToken), visible: false)
        appState.laaMacOnScreenChanged(false)
        XCTAssertFalse(appState.laaMacWindowOnScreen)
        await appState.chatListPollTick()
        XCTAssertEqual(reads.probes, 1, "Occluded window skips registry poll")

        activity.updateWindowVisibility(id: ObjectIdentifier(windowToken), visible: true)
        appState.laaMacOnScreenChanged(true)
        XCTAssertTrue(appState.laaMacWindowOnScreen)
        await appState.chatListPollTick()
        XCTAssertEqual(reads.probes, 2, "Uncovered window resumes registry poll")
    }

    func testMenuBuilderPrunesWindowTabbingAndPreservesAppCommands() {
        let tabCommands = [
            UICommand(title: "Show Tab Bar", action: NSSelectorFromString("toggleTabBar:")),
            UICommand(title: "Show All Tabs", action: NSSelectorFromString("toggleTabOverview:")),
            UICommand(title: "Show Previous Tab", action: NSSelectorFromString("selectPreviousTab:")),
            UICommand(title: "Show Next Tab", action: NSSelectorFromString("selectNextTab:")),
            UICommand(title: "Move Tab to New Window", action: NSSelectorFromString("moveTabToNewWindow:")),
            UICommand(title: "Merge All Windows", action: NSSelectorFromString("mergeAllWindows:"))
        ]
        let keepReload = UICommand(title: "Reload", action: NSSelectorFromString("reload:"))
        let keepFit = UICommand(title: "Fit Window", action: NSSelectorFromString("fitWindow:"))
        let tabOnlyInlineGroup = UIMenu(options: .displayInline, children: tabCommands)
        let mixedInlineGroup = UIMenu(options: .displayInline, children: [tabCommands[0], keepFit])
        let windowMenu = UIMenu(title: "Window", children: [keepReload, tabOnlyInlineGroup, mixedInlineGroup])

        let pruned = LAAMacMenuBuilder.prunedElement(windowMenu) as? UIMenu
        XCTAssertNotNil(pruned)
        XCTAssertEqual(pruned?.children.count, 2)
        XCTAssertEqual((pruned?.children.first as? UICommand)?.title, "Reload")
        let keptMixed = pruned?.children.last as? UIMenu
        XCTAssertEqual(keptMixed?.children.compactMap { ($0 as? UICommand)?.title }, ["Fit Window"])
    }

    func testTurnOffAutomaticWindowTabbingResetsAppKitFlag() {
        LAAMacWindow.turnOffAutomaticWindowTabbing()
        guard let windowClass = NSClassFromString("NSWindow"),
              let getter = class_getClassMethod(windowClass, NSSelectorFromString("allowsAutomaticWindowTabbing")) else {
            return XCTFail("NSWindow.allowsAutomaticWindowTabbing unavailable on Mac Catalyst")
        }
        typealias GetBool = @convention(c) (AnyClass, Selector) -> Bool
        let allows = unsafeBitCast(method_getImplementation(getter), to: GetBool.self)(
            windowClass, NSSelectorFromString("allowsAutomaticWindowTabbing")
        )
        XCTAssertFalse(allows)
    }

    func testWorkStatusPausesWhenInactiveOrReduceMotion() {
        XCTAssertTrue(LAAWorkStatusMark.shouldAnimate(status: .running, reduceMotion: false, sceneActive: true, visibleActive: true))
        XCTAssertFalse(LAAWorkStatusMark.shouldAnimate(status: .running, reduceMotion: false, sceneActive: true, visibleActive: false))
        XCTAssertFalse(LAAWorkStatusMark.shouldAnimate(status: .running, reduceMotion: true, sceneActive: true, visibleActive: true))
        XCTAssertFalse(LAAWorkStatusMark.shouldAnimate(status: .waiting, reduceMotion: false, sceneActive: true, visibleActive: true))
    }

    func testBGMDeckTimelinesRequireVisibleActivePlaybackAndOnlyLiveRadioSweeps() {
        func check(
            _ state: LAABGMState = .playing,
            scenePhase: ScenePhase = .active,
            visibleActive: Bool = true,
            reduceMotion: Bool = false,
            expectAnimation: Bool,
            line: UInt = #line
        ) {
            let eq = LAABGMNowPlayingCard.shouldAnimateEQ(
                playerState: state, reduceMotion: reduceMotion,
                scenePhase: scenePhase, visibleActive: visibleActive
            )
            XCTAssertEqual(eq, expectAnimation, "EQ for either source", line: line)
            for live in [true, false] {
                let sweep = LAABGMNowPlayingCard.shouldSweepLED(
                    playerState: state, isLiveStream: live, reduceMotion: reduceMotion,
                    scenePhase: scenePhase, visibleActive: visibleActive
                )
                XCTAssertEqual(sweep, live && expectAnimation, "LED live=\(live)", line: line)
            }
        }

        check(expectAnimation: true)
        // Catalyst can keep the scene active while unfocused, hidden or fully occluded.
        check(visibleActive: false, expectAnimation: false)
        check(scenePhase: .inactive, expectAnimation: false)
        check(scenePhase: .background, expectAnimation: false)
        check(reduceMotion: true, expectAnimation: false)
        check(.pausedForVoice, expectAnimation: false)
        check(.loading, expectAnimation: false)
        check(.idle, expectAnimation: false)
        check(.failed, expectAnimation: false)
    }

    func testBGMDeckSharesCalendarHoverOpacity() {
        XCTAssertEqual(LAAOpacity.hover, 0.55)
        XCTAssertEqual(LAABGMDeckHover.hoverOpacity, LAAOpacity.hover)
    }

    func testBGMDeckHoverReleaseAndTimelineOcclusionResumeLifecycle() {
        // Hover enters, releases on exit, and releases when disabled.
        var hovered = LAABGMDeckHover.nextHovered(enabled: true, inside: true)
        XCTAssertTrue(hovered)
        XCTAssertEqual(LAABGMDeckHover.outlineOpacity(enabled: true, hovered: hovered), LAABGMDeckHover.hoverOpacity, accuracy: 0.0001)

        // Disable while pointer is still inside (e.g., carousel item becomes hero).
        hovered = LAABGMDeckHover.nextHovered(enabled: false, inside: true)
        XCTAssertFalse(hovered)
        XCTAssertEqual(LAABGMDeckHover.outlineOpacity(enabled: false, hovered: true), 0)

        // Re-enter and release on pointer exit.
        hovered = LAABGMDeckHover.nextHovered(enabled: true, inside: true)
        XCTAssertTrue(hovered)
        hovered = LAABGMDeckHover.nextHovered(enabled: true, inside: false)
        XCTAssertFalse(hovered)
        XCTAssertEqual(LAABGMDeckHover.outlineOpacity(enabled: true, hovered: hovered), 0)

        // Visibility lifecycle: active -> hidden/occluded stops both EQ and live LED -> re-display resumes.
        let transitions: [(visibleActive: Bool, scenePhase: ScenePhase, expectEQ: Bool, expectLiveLED: Bool)] = [
            (true, .active, true, true),
            (false, .active, false, false), // occluded / hidden Catalyst window
            (true, .active, true, true),   // re-displayed
            (true, .background, false, false),
            (true, .active, true, true),
        ]
        for step in transitions {
            XCTAssertEqual(
                LAABGMNowPlayingCard.shouldAnimateEQ(
                    playerState: .playing, reduceMotion: false,
                    scenePhase: step.scenePhase, visibleActive: step.visibleActive
                ),
                step.expectEQ
            )
            XCTAssertEqual(
                LAABGMNowPlayingCard.shouldSweepLED(
                    playerState: .playing, isLiveStream: true, reduceMotion: false,
                    scenePhase: step.scenePhase, visibleActive: step.visibleActive
                ),
                step.expectLiveLED
            )
            XCTAssertFalse(
                LAABGMNowPlayingCard.shouldSweepLED(
                    playerState: .playing, isLiveStream: false, reduceMotion: false,
                    scenePhase: step.scenePhase, visibleActive: step.visibleActive
                )
            )
        }

        // Transport labels align with toggle() action across all player states.
        XCTAssertEqual(LAABGMNowPlayingCard.toggleAccessibilityKey(playerState: .playing, isActive: true), "Pause")
        XCTAssertEqual(LAABGMNowPlayingCard.toggleAccessibilityKey(playerState: .loading, isActive: true), "Stop")
        XCTAssertEqual(LAABGMNowPlayingCard.toggleAccessibilityKey(playerState: .pausedForVoice, isActive: true), "Stop")
        XCTAssertEqual(LAABGMNowPlayingCard.toggleAccessibilityKey(playerState: .idle, isActive: false), "Play")
        XCTAssertEqual(LAABGMNowPlayingCard.toggleAccessibilityKey(playerState: .failed, isActive: false), "Play")
    }

    func testBGMDeckTimelinesPauseWhenWindowOffScreenTabInactiveOrBehindSettingsCard() {
        func check(
            windowOnScreen: Bool = true,
            tabActive: Bool = true,
            behindSettingsCard: Bool = false,
            expectAnimation: Bool,
            line: UInt = #line
        ) {
            let eq = LAABGMNowPlayingCard.shouldAnimateEQ(
                playerState: .playing, reduceMotion: false,
                scenePhase: .active, visibleActive: true,
                windowOnScreen: windowOnScreen, tabActive: tabActive,
                behindSettingsCard: behindSettingsCard
            )
            XCTAssertEqual(eq, expectAnimation, "EQ", line: line)
            let sweep = LAABGMNowPlayingCard.shouldSweepLED(
                playerState: .playing, isLiveStream: true, reduceMotion: false,
                scenePhase: .active, visibleActive: true,
                windowOnScreen: windowOnScreen, tabActive: tabActive,
                behindSettingsCard: behindSettingsCard
            )
            XCTAssertEqual(sweep, expectAnimation, "LED", line: line)
        }

        // Baseline: visible, active tab, uncovered window animates both timelines.
        check(expectAnimation: true)
        // Window off-screen stops both 20 Hz LED sweep and 24 Hz EQ animation.
        check(windowOnScreen: false, expectAnimation: false)
        // Inactive tab stops both.
        check(tabActive: false, expectAnimation: false)
        // Covered by the settings card stops both.
        check(behindSettingsCard: true, expectAnimation: false)

        // Occlusion -> resume cycle returns true once all visibility flags clear.
        let cycle: [(windowOnScreen: Bool, tabActive: Bool, behindSettingsCard: Bool, expect: Bool)] = [
            (true, true, false, true),
            (false, true, false, false),
            (true, true, false, true),
            (true, false, false, false),
            (true, true, false, true),
            (true, true, true, false),
            (true, true, false, true),
        ]
        for step in cycle {
            XCTAssertEqual(
                LAABGMNowPlayingCard.shouldAnimateEQ(
                    playerState: .playing, reduceMotion: false,
                    scenePhase: .active, visibleActive: true,
                    windowOnScreen: step.windowOnScreen, tabActive: step.tabActive,
                    behindSettingsCard: step.behindSettingsCard
                ),
                step.expect
            )
            XCTAssertEqual(
                LAABGMNowPlayingCard.shouldSweepLED(
                    playerState: .playing, isLiveStream: true, reduceMotion: false,
                    scenePhase: .active, visibleActive: true,
                    windowOnScreen: step.windowOnScreen, tabActive: step.tabActive,
                    behindSettingsCard: step.behindSettingsCard
                ),
                step.expect
            )
        }
    }

    func testSendUsesStaticGlassEvenInTheActiveWindow() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 120, height: 120))
        func hasRotation(_ layer: CALayer) -> Bool {
            let rotates = (layer.animationKeys() ?? []).contains { key in
                let path = (layer.animation(forKey: key) as? CAPropertyAnimation)?.keyPath ?? ""
                return path.contains("rotation") || key.contains("glassRimReflection")
            }
            return rotates || (layer.sublayers ?? []).contains(where: hasRotation)
        }
        for enabled in [false, true] {
            let host = UIHostingController(rootView: LAAGlassActionButton(systemImage: "arrow.up", label: "Send", enabled: enabled) {})
            host.view.frame = window.bounds
            window.rootViewController = host
            window.addSubview(host.view)
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
            XCTAssertTrue(host.view.window === window)
            XCTAssertFalse(hasRotation(host.view.layer))
            host.view.removeFromSuperview()
        }
    }

    func testWorkPulseAttachesAndRemovesCoreAnimationWithLifecycle() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 120, height: 120))

        let dot = LAAPulsingDotUIView(frame: CGRect(x: 0, y: 0, width: 8, height: 8))
        dot.configure(color: .systemTeal, isAnimating: true)
        dot.layoutIfNeeded()
        XCTAssertNotNil(dot.dotLayer.path)
        XCTAssertFalse(dot.hasActivePulseAnimation)

        window.addSubview(dot)
        XCTAssertTrue(dot.hasActivePulseAnimation)

        dot.configure(color: .systemTeal, isAnimating: false)
        XCTAssertFalse(dot.hasActivePulseAnimation)

        dot.removeFromSuperview()
        XCTAssertFalse(dot.hasActivePulseAnimation)
    }

    func testShouldPollGatesMacOffScreenWindowsAndPreservesSideBySideAndIOS() {
        // Mac desktop: active or unfocused-visible continues polling; hidden/occluded or background stops.
        XCTAssertTrue(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: true))
        XCTAssertTrue(LAAAppActivityState.shouldPoll(scenePhase: .inactive, isOnScreen: true, desktop: true))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: false, desktop: true))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .inactive, isOnScreen: false, desktop: true))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .background, isOnScreen: true, desktop: true))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .background, isOnScreen: false, desktop: true))

        // iOS: preserves strict scenePhase == .active behavior.
        XCTAssertTrue(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: false))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .inactive, isOnScreen: true, desktop: false))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .background, isOnScreen: true, desktop: false))

        // iOS resident tabs and pushed navigation destinations pause polling when another tab
        // is selected or a pushed detail screen covers the list.
        XCTAssertTrue(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true, covered: false))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false, covered: false))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true, covered: true))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: true, tabActive: false, covered: false))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: true, tabActive: true, covered: true))

        // Decision Dock badge sync slows down when off-screen instead of polling every 15s.
        XCTAssertEqual(LAADecisionBadgeSync.pollInterval(onScreen: true), LAADecisionBadgeSync.activePollInterval)
        XCTAssertEqual(LAADecisionBadgeSync.pollInterval(onScreen: false), LAADecisionBadgeSync.offScreenPollInterval)
        XCTAssertGreaterThan(LAADecisionBadgeSync.offScreenPollInterval, LAADecisionBadgeSync.activePollInterval)

        // Default EnvironmentValues keeps iOS and unconfigured previews on-screen and active.
        XCTAssertTrue(EnvironmentValues().laaWindowOnScreen)
        XCTAssertTrue(EnvironmentValues().laaTabActive)
    }

    @MainActor
    func testAppActivityMacBackgroundLaunchSeedsInactiveAndOccludedFromAppKitSnapshot() {
        let center = NotificationCenter()
        let mainWindow = NSObject()
        let settingsWindow = NSObject()
        let helperWindow = NSObject()

        var snapshot = LAAMacAppKitSnapshot(
            isActive: false,
            isHidden: false,
            windows: [
                LAAMacWindowSnapshot(
                    id: ObjectIdentifier(mainWindow),
                    isVisible: true,
                    isMiniaturized: false,
                    isOcclusionVisible: false,
                    isContentWindow: true
                ),
                // Non-content helper window reporting occlusion visible must never poison occlusion.
                LAAMacWindowSnapshot(
                    id: ObjectIdentifier(helperWindow),
                    isVisible: true,
                    isMiniaturized: false,
                    isOcclusionVisible: true,
                    isContentWindow: false
                ),
            ]
        )

        let activity = LAAAppActivity(
            notificationCenter: center,
            initialActive: nil,
            macSnapshotProvider: { snapshot }
        )
        XCTAssertFalse(activity.isVisibleActive, "Background open -g launch starts inactive when NSApplication.isActive is false")
        XCTAssertFalse(activity.isOnScreen, "Background launch behind another app starts occluded")

        // UIKit startup activation notifications on Mac Catalyst must NOT clobber AppKit's inactive/occluded truth.
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        center.post(name: UIScene.didActivateNotification, object: nil)
        center.post(name: UIWindow.didBecomeVisibleNotification, object: nil)
        center.post(name: Notification.Name("NSApplicationDidFinishLaunchingNotification"), object: nil)
        XCTAssertFalse(activity.isVisibleActive, "UIKit activation must not promote background Catalyst app to visible-active")
        XCTAssertFalse(activity.isOnScreen, "UIKit activation must not clear AppKit occlusion")

        // Uncovering window side-by-side (still unfocused): polling resumes, video/animations stay paused.
        snapshot = LAAMacAppKitSnapshot(
            isActive: false,
            isHidden: false,
            windows: [
                LAAMacWindowSnapshot(
                    id: ObjectIdentifier(mainWindow),
                    isVisible: true,
                    isMiniaturized: false,
                    isOcclusionVisible: true,
                    isContentWindow: true
                ),
            ]
        )
        center.post(name: Notification.Name("NSWindowDidChangeOcclusionStateNotification"), object: mainWindow)
        XCTAssertFalse(activity.isVisibleActive, "Unfocused visible window keeps animations/video paused")
        XCTAssertTrue(activity.isOnScreen, "Unfocused visible side-by-side window stays on-screen for polling")

        // Focusing app resumes both animations/video and polling.
        snapshot = LAAMacAppKitSnapshot(
            isActive: true,
            isHidden: false,
            windows: snapshot.windows
        )
        center.post(name: Notification.Name("NSApplicationDidBecomeActiveNotification"), object: nil)
        XCTAssertTrue(activity.isVisibleActive)
        XCTAssertTrue(activity.isOnScreen)

        // Miniaturizing the only window marks off-screen even when isVisible becomes false.
        snapshot = LAAMacAppKitSnapshot(
            isActive: true,
            isHidden: false,
            windows: [
                LAAMacWindowSnapshot(
                    id: ObjectIdentifier(mainWindow),
                    isVisible: false,
                    isMiniaturized: true,
                    isOcclusionVisible: false,
                    isContentWindow: true
                ),
            ]
        )
        center.post(name: Notification.Name("NSWindowDidMiniaturizeNotification"), object: mainWindow)
        XCTAssertFalse(activity.isVisibleActive, "Miniaturized window pauses animations/video")
        XCTAssertFalse(activity.isOnScreen, "Miniaturized window pauses polling")

        // Two windows (main occluded, settings visible): closing settings while it is still
        // present in NSApp.windows (willClose timing) immediately drops back to occluded.
        snapshot = LAAMacAppKitSnapshot(
            isActive: false,
            isHidden: false,
            windows: [
                LAAMacWindowSnapshot(
                    id: ObjectIdentifier(mainWindow),
                    isVisible: true,
                    isMiniaturized: false,
                    isOcclusionVisible: false,
                    isContentWindow: true
                ),
                LAAMacWindowSnapshot(
                    id: ObjectIdentifier(settingsWindow),
                    isVisible: true,
                    isMiniaturized: false,
                    isOcclusionVisible: true,
                    isContentWindow: true
                ),
            ]
        )
        center.post(name: Notification.Name("NSWindowDidChangeOcclusionStateNotification"), object: settingsWindow)
        XCTAssertTrue(activity.isOnScreen, "Visible secondary window keeps app on-screen")

        center.post(name: Notification.Name("NSWindowWillCloseNotification"), object: settingsWindow)
        XCTAssertFalse(activity.isOnScreen, "NSWindowWillClose excludes the closing window before AppKit removes it")
    }

    func testWindowlessStartupDiffersFromUnavailableAppKit() {
        let center = NotificationCenter()
        var snapshot: LAAMacAppKitSnapshot?
        let activity = LAAAppActivity(notificationCenter: center, initialActive: true) { snapshot }
        XCTAssertTrue(activity.isOnScreen, "No AppKit data preserves the UIKit fallback")
        snapshot = LAAMacAppKitSnapshot(isActive: true, isHidden: false, windows: [])
        center.post(name: Notification.Name("NSApplicationDidFinishLaunchingNotification"), object: nil)
        XCTAssertFalse(activity.isOnScreen, "Do not poll before the first content window appears")
        snapshot = nil
        activity.syncFromAppKit()
        XCTAssertFalse(activity.isOnScreen, "A failed read preserves the last known visibility")
    }

    func testLastContentWindowClosePausesReadsUntilVisibleWindowReturns() {
        let center = NotificationCenter()
        let main = NSObject()
        let helper = NSObject()
        let content = LAAMacWindowSnapshot(
            id: ObjectIdentifier(main), isVisible: true, isMiniaturized: false,
            isOcclusionVisible: true, isContentWindow: true
        )
        let panel = LAAMacWindowSnapshot(
            id: ObjectIdentifier(helper), isVisible: true, isMiniaturized: false,
            isOcclusionVisible: true, isContentWindow: false
        )
        var windows = [content, panel]
        let activity = LAAAppActivity(notificationCenter: center, initialActive: true) {
            LAAMacAppKitSnapshot(isActive: true, isHidden: false, windows: windows)
        }
        XCTAssertTrue(activity.isVisibleActive)
        center.post(name: Notification.Name("NSWindowWillCloseNotification"), object: main)
        XCTAssertFalse(activity.isOnScreen, "The closing window may still be in NSApp.windows")
        XCTAssertFalse(activity.isVisibleActive)

        windows = [panel]
        center.post(name: Notification.Name("NSApplicationDidResignActiveNotification"), object: nil)
        XCTAssertFalse(activity.isOnScreen, "Helper windows cannot keep polling alive")
        windows = []
        center.post(name: UIScene.didActivateNotification, object: nil)
        XCTAssertFalse(activity.isVisibleActive)
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: activity.isOnScreen, desktop: true))

        windows = [content]
        center.post(name: UIWindow.didBecomeVisibleNotification, object: nil)
        XCTAssertTrue(activity.isOnScreen)
        XCTAssertTrue(activity.isVisibleActive)
    }

    func testUnhideWithoutContentDoesNotPublishSpuriousResume() {
        let center = NotificationCenter()
        let window = NSObject()
        var windows = [LAAMacWindowSnapshot(
            id: ObjectIdentifier(window), isVisible: true, isMiniaturized: false,
            isOcclusionVisible: true, isContentWindow: true
        )]
        let activity = LAAAppActivity(notificationCenter: center, initialActive: true) {
            LAAMacAppKitSnapshot(isActive: true, isHidden: false, windows: windows)
        }
        center.post(name: Notification.Name("NSApplicationDidHideNotification"), object: nil)
        windows = []
        var visibility: [Bool] = []
        let observation = activity.$state.map(\.isOnScreen).removeDuplicates().sink { visibility.append($0) }
        defer { observation.cancel() }
        center.post(name: Notification.Name("NSApplicationDidUnhideNotification"), object: nil)
        center.post(name: Notification.Name("NSApplicationDidBecomeActiveNotification"), object: nil)
        XCTAssertEqual(visibility, [false], "Do not wake polling even transiently before checking the windows")
        XCTAssertFalse(activity.isVisibleActive)
    }

    @MainActor
    func testReadMacAppKitSnapshotInspectsLiveNSApplicationOnCatalyst() {
        let snapshot = LAAAppActivity.readMacAppKitSnapshot()
        XCTAssertNotNil(snapshot, "Mac Catalyst runtime should expose NSApplication snapshot via ObjC runtime")
        if let snapshot {
            let contentWindows = snapshot.windows.filter { $0.isContentWindow && ($0.isVisible || $0.isMiniaturized) }
            XCTAssertFalse(contentWindows.isEmpty, "Live Catalyst test host should report at least one content window")
        }
    }

    func testPlanPaymentsAndRoutineMacSectionCommandsMatchScheduleAndGoals() {
        var createdPayments = 0
        var reloadedPayments = 0
        let payments = LAATodayPaymentsView.macCommands(
            paired: true,
            canCreate: true,
            loading: false,
            create: { createdPayments += 1 },
            reload: { reloadedPayments += 1 }
        )
        XCTAssertEqual(payments.newTitle, LAACopy.Today.addPayment)
        XCTAssertEqual(payments.newShortcut, "n")
        XCTAssertEqual(payments.newModifiers, [.command, .shift])
        XCTAssertTrue(payments.canCreate)
        XCTAssertFalse(payments.canSearch)
        XCTAssertTrue(payments.canReload)
        payments.create()
        payments.reload()
        XCTAssertEqual(createdPayments, 1)
        XCTAssertEqual(reloadedPayments, 1)

        let paymentsLoading = LAATodayPaymentsView.macCommands(paired: true, canCreate: true, loading: true, create: {}, reload: {})
        XCTAssertFalse(paymentsLoading.canCreate)
        XCTAssertFalse(paymentsLoading.canReload)

        let paymentsOffline = LAATodayPaymentsView.macCommands(paired: false, canCreate: true, loading: false, create: {}, reload: {})
        XCTAssertFalse(paymentsOffline.canCreate)
        XCTAssertFalse(paymentsOffline.canReload)

        var createdRoutine = 0
        var reloadedRoutine = 0
        let routine = LAATodayRoutineView.macCommands(
            paired: true,
            canCreate: true,
            loading: false,
            create: { createdRoutine += 1 },
            reload: { reloadedRoutine += 1 }
        )
        XCTAssertEqual(routine.newTitle, LAACopy.Today.addRoutine)
        XCTAssertEqual(routine.newShortcut, "n")
        XCTAssertEqual(routine.newModifiers, [.command, .shift])
        XCTAssertTrue(routine.canCreate)
        XCTAssertFalse(routine.canSearch)
        XCTAssertTrue(routine.canReload)
        routine.create()
        routine.reload()
        XCTAssertEqual(createdRoutine, 1)
        XCTAssertEqual(reloadedRoutine, 1)

        let routineLoading = LAATodayRoutineView.macCommands(paired: true, canCreate: true, loading: true, create: {}, reload: {})
        XCTAssertFalse(routineLoading.canCreate)
        XCTAssertFalse(routineLoading.canReload)

        let routineOffline = LAATodayRoutineView.macCommands(paired: false, canCreate: true, loading: false, create: {}, reload: {})
        XCTAssertFalse(routineOffline.canCreate)
        XCTAssertFalse(routineOffline.canReload)
    }

    func testTodayDesktopLinkCannotUndoEscapeOrManualSelection() {
        let event = LAACalendarEvent(id: "work:ev", title: "Review", start: Date(), end: Date(),
                                     allDay: false, location: nil)
        for choice in [nil, "other:ev", "work:ev"] as [String?] {
            var selection = LAATodayDesktopSelection.EventSelection()
            XCTAssertTrue(selection.beginLink(calendarID: "work", eventID: "ev", cached: event))
            selection.selectedID = choice
            XCTAssertFalse(selection.isResolving)
            XCTAssertFalse(selection.finishLink(event), "A late success must not move the selected day")
            XCTAssertFalse(selection.finishLink(nil), "A late failure must not display an error")
            XCTAssertEqual(selection.selectedID, choice)
            XCTAssertEqual(selection.linkedEvent?.id, choice == event.id ? event.id : nil)
            XCTAssertFalse(selection.beginLink(calendarID: "work", eventID: "ev", cached: event))
        }
    }

    func testTodayDesktopLinkWaitsForItsCalendarAndFinishesOnce() {
        var other = LAACalendarEvent(id: "other:ev", title: "Other", start: Date(), end: Date(),
                                     allDay: false, location: nil)
        other.googleID = "ev"
        var selection = LAATodayDesktopSelection.EventSelection()
        XCTAssertTrue(selection.beginLink(calendarID: "work", eventID: "ev", cached: nil))
        XCTAssertTrue(selection.isResolving)
        XCTAssertEqual(selection.selectedID, "work:ev")
        XCTAssertNil(LAATodayDesktopSelection.resolveEvent(selectedID: selection.selectedID, in: [other]))
        let resolved = LAACalendarEvent(id: "work:ev", title: "Review", start: Date(), end: Date(),
                                        allDay: false, location: nil)
        XCTAssertTrue(selection.finishLink(resolved))
        XCTAssertFalse(selection.isResolving)
        XCTAssertEqual(selection.linkedEvent?.id, resolved.id)
        XCTAssertFalse(selection.finishLink(nil))
        XCTAssertEqual(selection.selectedID, resolved.id)
    }

    func testTodayDesktopLinkFailureKeepsOnlyAvailableDetail() {
        let cached = LAACalendarEvent(id: "work:ev", title: "Review", start: Date(), end: Date(),
                                      allDay: false, location: nil)
        for event in [cached, nil] {
            var selection = LAATodayDesktopSelection.EventSelection()
            XCTAssertTrue(selection.beginLink(calendarID: "work", eventID: "ev", cached: event))
            XCTAssertTrue(selection.finishLink(nil))
            XCTAssertFalse(selection.isResolving)
            XCTAssertEqual(selection.selectedID, event?.id)
            XCTAssertEqual(selection.linkedEvent?.id, event?.id)
        }
    }

    func testTodayDesktopSelectionResolvesByIDGoogleIDAndFallback() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        let day = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 12)))
        var live = LAACalendarEvent(
            id: "primary:ev1", title: "Standup",
            start: day.addingTimeInterval(10 * 3600), end: day.addingTimeInterval(11 * 3600),
            allDay: false, location: nil
        )
        live.googleID = "ev1"
        var linked = LAACalendarEvent(
            id: "work:ev2", title: "Deep-linked Review",
            start: day.addingTimeInterval(14 * 3600), end: day.addingTimeInterval(15 * 3600),
            allDay: false, location: nil
        )
        linked.googleID = "ev2"

        XCTAssertEqual(LAATodayDesktopSelection.resolveEvent(selectedID: "primary:ev1", in: [live], fallback: linked)?.id, "primary:ev1")
        XCTAssertEqual(LAATodayDesktopSelection.resolveEvent(selectedID: "ev1", in: [live], fallback: linked)?.id, "primary:ev1")
        XCTAssertEqual(LAATodayDesktopSelection.resolveEvent(selectedID: "work:ev2", in: [live], fallback: linked)?.id, "work:ev2")
        XCTAssertEqual(LAATodayDesktopSelection.resolveEvent(selectedID: "ev2", in: [live], fallback: linked)?.id, "work:ev2")
        XCTAssertNil(LAATodayDesktopSelection.resolveEvent(selectedID: "missing", in: [live], fallback: linked))
        XCTAssertNil(LAATodayDesktopSelection.resolveEvent(selectedID: nil, in: [live], fallback: linked))
    }

    func testTodayDesktopSelectionReconcilePreservesInFlightDeepLinkUntilLoaded() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        let day = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 12)))
        var event = LAACalendarEvent(
            id: "primary:ev1", title: "Sync",
            start: day.addingTimeInterval(10 * 3600), end: day.addingTimeInterval(11 * 3600),
            allDay: false, location: nil
        )
        event.googleID = "ev1"

        // Before initial load completes, preserve the selected ID (fixes scheduleSplit wiping deep links on first frame).
        XCTAssertEqual(
            LAATodayDesktopSelection.reconciledSelectionID("ev1", loaded: false, isLoading: false, events: []),
            "ev1"
        )
        // While a range refresh is in flight (e.g. moving selectedDate to a linked event's day), preserve selection.
        XCTAssertEqual(
            LAATodayDesktopSelection.reconciledSelectionID("ev1", loaded: true, isLoading: true, events: []),
            "ev1"
        )
        // Once settled, keep matching id, googleID, or deep-link fallback, and drop missing IDs.
        XCTAssertEqual(
            LAATodayDesktopSelection.reconciledSelectionID("ev1", loaded: true, isLoading: false, events: [event]),
            "ev1"
        )
        XCTAssertEqual(
            LAATodayDesktopSelection.reconciledSelectionID("primary:ev1", loaded: true, isLoading: false, events: [], fallback: event),
            "primary:ev1"
        )
        XCTAssertNil(
            LAATodayDesktopSelection.reconciledSelectionID("gone", loaded: true, isLoading: false, events: [event])
        )
    }

    func testTodayDesktopSelectionNavigableRowsAndArrowStepRespectVisibleDays() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        let dec11 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 11)))
        let dec12 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 12)))
        let dec13 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 13)))

        let offDay = LAACalendarEvent(
            id: "e-dec11", title: "Yoga",
            start: dec11.addingTimeInterval(9 * 3600), end: dec11.addingTimeInterval(10 * 3600),
            allDay: false, location: nil
        )
        var multiDay = LAACalendarEvent(
            id: "cal:e-multi", title: "Expo",
            start: dec12, end: try XCTUnwrap(cal.date(byAdding: .day, value: 2, to: dec12)),
            allDay: true, location: nil
        )
        multiDay.googleID = "e-multi"
        var afternoon = LAACalendarEvent(
            id: "cal:e-pm", title: "Review",
            start: dec12.addingTimeInterval(15 * 3600), end: dec12.addingTimeInterval(16 * 3600),
            allDay: false, location: nil
        )
        afternoon.googleID = "e-pm"
        let nextDay = LAACalendarEvent(
            id: "e-dec13", title: "Sprint",
            start: dec13.addingTimeInterval(10 * 3600), end: dec13.addingTimeInterval(11 * 3600),
            allDay: false, location: nil
        )
        let all = [offDay, multiDay, afternoon, nextDay]

        // In Month/Day mode (showing only dec12), keyboard traversal excludes dec11 & dec13 events.
        let singleDayRows = LAATodayDesktopSelection.navigableRows(for: [dec12], events: all, calendar: cal)
        XCTAssertEqual(singleDayRows.map(\.eventID), ["cal:e-multi", "cal:e-pm"])

        // In Week mode (dec12 + dec13), multiDay appears once with its first visible day's unique scrollID.
        let weekRows = LAATodayDesktopSelection.navigableRows(for: [dec12, dec13], events: all, calendar: cal)
        XCTAssertEqual(weekRows.map(\.eventID), ["cal:e-multi", "cal:e-pm", "e-dec13"])
        XCTAssertEqual(weekRows[0].scrollID, LAATodayDesktopSelection.rowScrollID(day: dec12, eventID: "cal:e-multi"))
        XCTAssertEqual(Set(weekRows.map(\.scrollID)).count, weekRows.count)

        // Stepping from nil selects first (down) or last (up); stepping from a googleID advances cleanly.
        XCTAssertEqual(LAATodayDesktopSelection.stepSelection(currentID: nil, delta: 1, rows: weekRows)?.eventID, "cal:e-multi")
        XCTAssertEqual(LAATodayDesktopSelection.stepSelection(currentID: nil, delta: -1, rows: weekRows)?.eventID, "e-dec13")
        XCTAssertEqual(LAATodayDesktopSelection.stepSelection(currentID: "e-multi", delta: 1, rows: weekRows)?.eventID, "cal:e-pm")
        XCTAssertEqual(LAATodayDesktopSelection.stepSelection(currentID: "e-pm", delta: -1, rows: weekRows)?.eventID, "cal:e-multi")
    }

    func testBrainDesktopAllowsRemoteSourceGatesCatalystToBridgeFixtureOnly() {
        XCTAssertFalse(LAABrainDesktopNavigation.allowsRemoteSource(macCatalyst: true, showMacSource: true, useBridgeFixture: false))
        XCTAssertTrue(LAABrainDesktopNavigation.allowsRemoteSource(macCatalyst: true, showMacSource: false, useBridgeFixture: true))
        XCTAssertTrue(LAABrainDesktopNavigation.allowsRemoteSource(macCatalyst: false, showMacSource: true, useBridgeFixture: false))
        XCTAssertFalse(LAABrainDesktopNavigation.allowsRemoteSource(macCatalyst: false, showMacSource: false, useBridgeFixture: false))
    }

    func testBrainDesktopCommandAvailabilityMatchesOperableSourcesAndModalState() {
        let idle = LAABrainDesktopNavigation.commandAvailability(
            localReady: false, remoteBrowserAvailable: false, isLoading: false, modalOpen: false
        )
        XCTAssertFalse(idle.canCreate)
        XCTAssertFalse(idle.canSearch)
        XCTAssertFalse(idle.canReload)

        let ready = LAABrainDesktopNavigation.commandAvailability(
            localReady: true, remoteBrowserAvailable: false, isLoading: false, modalOpen: false
        )
        XCTAssertTrue(ready.canCreate)
        XCTAssertTrue(ready.canSearch)
        XCTAssertTrue(ready.canReload)

        let loading = LAABrainDesktopNavigation.commandAvailability(
            localReady: true, remoteBrowserAvailable: false, isLoading: true, modalOpen: false
        )
        XCTAssertTrue(loading.canCreate)
        XCTAssertTrue(loading.canSearch)
        XCTAssertFalse(loading.canReload)

        let modal = LAABrainDesktopNavigation.commandAvailability(
            localReady: true, remoteBrowserAvailable: false, isLoading: false, modalOpen: true
        )
        XCTAssertFalse(modal.canCreate)
        XCTAssertTrue(modal.canSearch)
        XCTAssertTrue(modal.canReload)
    }

    func testBrainDesktopNavigationDeduplicatesPathsAndAdvancesKeyboardSelection() {
        let deduplicated = LAABrainDesktopNavigation.deduplicatedPaths([
            "Company/A.md", "Company/A.md", "Company/B.md", "Company/A.md", "Company/C.md"
        ])
        XCTAssertEqual(deduplicated, ["Company/A.md", "Company/B.md", "Company/C.md"])

        XCTAssertNil(LAABrainDesktopNavigation.nextSelectionIndex(current: nil, count: 0, delta: 1))
        XCTAssertEqual(LAABrainDesktopNavigation.nextSelectionIndex(current: nil, count: 3, delta: 1), 0)
        XCTAssertEqual(LAABrainDesktopNavigation.nextSelectionIndex(current: nil, count: 3, delta: -1), 2)
        XCTAssertEqual(LAABrainDesktopNavigation.nextSelectionIndex(current: 0, count: 3, delta: 1), 1)
        XCTAssertEqual(LAABrainDesktopNavigation.nextSelectionIndex(current: 2, count: 3, delta: 1), 2)
        XCTAssertEqual(LAABrainDesktopNavigation.nextSelectionIndex(current: 0, count: 3, delta: -1), 0)

        XCTAssertEqual(LAABrainDesktopNavigation.returnSelectionIndex(current: nil, count: 3), 0)
        XCTAssertNil(LAABrainDesktopNavigation.returnSelectionIndex(current: 1, count: 3))
        XCTAssertNil(LAABrainDesktopNavigation.returnSelectionIndex(current: nil, count: 0))
    }

    func testBrainDesktopReconcileRenameUpdatesFolderAndSelection() {
        let selected = LAABrainReference(path: "Company/Sub/Plan.md", includeInbox: true, anchor: "Goals")

        let renamedFolder = LAABrainDesktopNavigation.reconcileRename(
            folder: "Company/Sub",
            folderOpen: true,
            selection: selected,
            oldPath: "Company",
            newPath: "Org",
            isFolder: true
        )
        XCTAssertEqual(renamedFolder.folder, "Org/Sub")
        XCTAssertTrue(renamedFolder.folderOpen)
        XCTAssertEqual(renamedFolder.selection?.path, "Org/Sub/Plan.md")
        XCTAssertEqual(renamedFolder.selection?.inbox, true)
        XCTAssertEqual(renamedFolder.selection?.anchor, "Goals")

        let renamedNote = LAABrainDesktopNavigation.reconcileRename(
            folder: "Company/Sub",
            folderOpen: true,
            selection: selected,
            oldPath: "Company/Sub/Plan.md",
            newPath: "Company/Sub/Roadmap.md",
            isFolder: false
        )
        XCTAssertEqual(renamedNote.folder, "Company/Sub")
        XCTAssertEqual(renamedNote.selection?.path, "Company/Sub/Roadmap.md")
        XCTAssertEqual(renamedNote.selection?.anchor, "Goals")

        let unrelated = LAABrainDesktopNavigation.reconcileRename(
            folder: "Company/Sub",
            folderOpen: true,
            selection: selected,
            oldPath: "Company/Sub/Other.md",
            newPath: "Company/Sub/Other2.md",
            isFolder: false
        )
        XCTAssertEqual(unrelated.folder, "Company/Sub")
        XCTAssertEqual(unrelated.selection, selected)
    }

    func testBrainDesktopReconcileDeleteClearsSelectionAndStepsUpDeletedFolder() {
        let selected = LAABrainReference(path: "Company/Sub/Plan.md", includeInbox: true)

        let deletedNote = LAABrainDesktopNavigation.reconcileDelete(
            folder: "Company/Sub",
            folderOpen: true,
            selection: selected,
            removedPath: "Company/Sub/Plan.md",
            isFolder: false
        )
        XCTAssertEqual(deletedNote.folder, "Company/Sub")
        XCTAssertTrue(deletedNote.folderOpen)
        XCTAssertNil(deletedNote.selection)

        let deletedSubfolder = LAABrainDesktopNavigation.reconcileDelete(
            folder: "Company/Sub",
            folderOpen: true,
            selection: selected,
            removedPath: "Company/Sub",
            isFolder: true
        )
        XCTAssertEqual(deletedSubfolder.folder, "Company")
        XCTAssertTrue(deletedSubfolder.folderOpen)
        XCTAssertNil(deletedSubfolder.selection)

        let deletedTopFolder = LAABrainDesktopNavigation.reconcileDelete(
            folder: "Company/Sub",
            folderOpen: true,
            selection: selected,
            removedPath: "Company",
            isFolder: true
        )
        XCTAssertEqual(deletedTopFolder.folder, "")
        XCTAssertFalse(deletedTopFolder.folderOpen)
        XCTAssertNil(deletedTopFolder.selection)

        let unrelated = LAABrainDesktopNavigation.reconcileDelete(
            folder: "Company/Sub",
            folderOpen: true,
            selection: selected,
            removedPath: "Archive",
            isFolder: true
        )
        XCTAssertEqual(unrelated.folder, "Company/Sub")
        XCTAssertTrue(unrelated.folderOpen)
        XCTAssertEqual(unrelated.selection, selected)
    }

    func testDecisionDesktopSelectionRespectsEscapeAndReconcilesAcrossPolls() {
        // Quiet loading only shows while idle & empty; explicit reloads always show loading.
        XCTAssertTrue(LAADecisionDesktopSelection.showsVisibleLoading(isLoaded: false, hasItems: false, quiet: true))
        XCTAssertFalse(LAADecisionDesktopSelection.showsVisibleLoading(isLoaded: false, hasItems: true, quiet: true))
        XCTAssertFalse(LAADecisionDesktopSelection.showsVisibleLoading(isLoaded: true, hasItems: false, quiet: true))
        XCTAssertFalse(LAADecisionDesktopSelection.showsVisibleLoading(isLoaded: true, hasItems: true, quiet: true))
        XCTAssertTrue(LAADecisionDesktopSelection.showsVisibleLoading(isLoaded: true, hasItems: true, quiet: false))

        // Initial load auto-selects first navigable row.
        XCTAssertEqual(
            LAADecisionDesktopSelection.reconcile(
                current: nil,
                availableIDs: ["dec_1", "dec_2", "settled_1"],
                navigableIDs: ["dec_1", "dec_2"],
                userCleared: false
            ),
            "dec_1"
        )
        // Explicit Escape stays cleared across later polls/item updates.
        XCTAssertNil(
            LAADecisionDesktopSelection.reconcile(
                current: nil,
                availableIDs: ["dec_1", "dec_2"],
                navigableIDs: ["dec_1", "dec_2"],
                userCleared: true
            )
        )
        // Valid selection (including folded settled row in availableIDs) is preserved.
        XCTAssertEqual(
            LAADecisionDesktopSelection.reconcile(
                current: "settled_1",
                availableIDs: ["dec_1", "settled_1"],
                navigableIDs: ["dec_1"],
                userCleared: false
            ),
            "settled_1"
        )
        // Vanished selection advances to first navigable row.
        XCTAssertEqual(
            LAADecisionDesktopSelection.reconcile(
                current: "dec_gone",
                availableIDs: ["dec_2", "dec_3"],
                navigableIDs: ["dec_2", "dec_3"],
                userCleared: false
            ),
            "dec_2"
        )

        // Arrow stepping and Return re-open after Escape.
        XCTAssertEqual(LAADecisionDesktopSelection.step(current: nil, navigableIDs: ["a", "b", "c"], delta: 1), "a")
        XCTAssertEqual(LAADecisionDesktopSelection.step(current: nil, navigableIDs: ["a", "b", "c"], delta: -1), "c")
        XCTAssertEqual(LAADecisionDesktopSelection.step(current: "a", navigableIDs: ["a", "b", "c"], delta: 1), "b")
        XCTAssertEqual(LAADecisionDesktopSelection.step(current: "a", navigableIDs: ["a", "b", "c"], delta: -1), "a")
        XCTAssertEqual(LAADecisionDesktopSelection.step(current: "c", navigableIDs: ["a", "b", "c"], delta: 1), "c")
        XCTAssertNil(LAADecisionDesktopSelection.step(current: nil, navigableIDs: [], delta: 1))
        XCTAssertEqual(LAADecisionDesktopSelection.returnSelection(current: nil, navigableIDs: ["a", "b"]), "a")
        XCTAssertEqual(LAADecisionDesktopSelection.returnSelection(current: "b", navigableIDs: ["a", "b"]), "b")

        // Proposal board Mac reload command gating matches Decision board.
        XCTAssertTrue(LAAToolProposalBoardView.macReloadEnabled(paired: true, loading: false))
        XCTAssertFalse(LAAToolProposalBoardView.macReloadEnabled(paired: true, loading: true))
        XCTAssertFalse(LAAToolProposalBoardView.macReloadEnabled(paired: false, loading: false))
    }

    func testWorkReviewerConditionalPollingSendsIfNoneMatchAndPreservesSnapshotOn304() async {
        let bodyV1 = Data(#"{"data":{"state":"queued","open":2,"deferred":0,"checkedAt":"2026-12-14T04:00:00.000Z","ultra2":{"active":3,"limit":5,"balance":2342.71,"rate":1.84,"observedAt":1797933822840},"events":[]},"requestId":"req_1"}"#.utf8)
        let bodyV2 = Data(#"{"data":{"state":"idle","open":0,"deferred":0,"checkedAt":"2026-12-14T04:05:00.000Z","events":[{"at":"2026-12-14T04:04:00.000Z","kind":"archived","count":2}]},"requestId":"req_2"}"#.utf8)
        ReviewerPollTestProtocol.paths = []
        ReviewerPollTestProtocol.ifNoneMatchValues = []
        ReviewerPollTestProtocol.replies = [
            .init(status: 200, headers: ["ETag": #"W/"rev-v1""#], body: bodyV1),
            .init(status: 304, headers: ["ETag": #"W/"rev-v1""#], body: Data()),
            .init(status: 200, headers: ["ETag": #"W/"rev-v2""#], body: bodyV2),
            .init(status: 503, headers: [:], body: Data()),
            .init(status: 200, headers: ["ETag": #"W/"rev-v2""#], body: bodyV2),
        ]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReviewerPollTestProtocol.self]
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: "dev-a", token: "fixture")
        let bridge = LAABridgeSession(client: LAABridgeClient(session: URLSession(configuration: config)),
                                      readCredentials: { credentials })

        var state = LAAWorkReviewerPollState()
        state.syncPairing(paired: true, deviceID: "dev-a")
        XCTAssertNil(state.requestETag)

        // 1) Initial 200 stores snapshot and ETag.
        let r1 = await LAAWorkReviewerPoll.fetch(bridge, ifNoneMatch: state.requestETag)
        state.apply(r1)
        XCTAssertEqual(state.snapshot?.state, "queued")
        XCTAssertEqual(state.snapshot?.open, 2)
        XCTAssertEqual(state.snapshot?.ultra2?.active, 3)
        XCTAssertEqual(state.snapshot?.ultra2?.limit, 5)
        XCTAssertEqual(state.snapshot?.ultra2?.balance, 2342.71)
        XCTAssertEqual(state.snapshot?.ultra2?.rate, 1.84)
        XCTAssertEqual(state.etag, #"W/"rev-v1""#)
        XCTAssertEqual(state.requestETag, #"W/"rev-v1""#)

        // 2) Steady-state 304 sends If-None-Match and leaves poll state completely identical (zero SwiftUI write).
        let before304 = state
        let r2 = await LAAWorkReviewerPoll.fetch(bridge, ifNoneMatch: state.requestETag)
        XCTAssertEqual(r2, .notModified(etag: #"W/"rev-v1""#))
        state.apply(r2)
        XCTAssertEqual(state, before304)

        // 3) Changed 200 updates snapshot and ETag.
        let r3 = await LAAWorkReviewerPoll.fetch(bridge, ifNoneMatch: state.requestETag)
        state.apply(r3)
        XCTAssertEqual(state.snapshot?.state, "idle")
        XCTAssertEqual(state.snapshot?.events.count, 1)
        XCTAssertEqual(state.etag, #"W/"rev-v2""#)

        // 4) Failure clears snapshot and ETag so the next poll does an unconditional fetch.
        let r4 = await LAAWorkReviewerPoll.fetch(bridge, ifNoneMatch: state.requestETag)
        XCTAssertEqual(r4, .failed)
        state.apply(r4)
        XCTAssertNil(state.snapshot)
        XCTAssertNil(state.etag)
        XCTAssertNil(state.requestETag)

        // 5) Recovery sends nil If-None-Match and restores snapshot.
        let r5 = await LAAWorkReviewerPoll.fetch(bridge, ifNoneMatch: state.requestETag)
        state.apply(r5)
        XCTAssertEqual(state.snapshot?.state, "idle")
        XCTAssertEqual(state.etag, #"W/"rev-v2""#)

        // 6) Pairing switch or unpairing drops cached ETag and snapshot.
        state.syncPairing(paired: true, deviceID: "dev-b")
        XCTAssertNil(state.snapshot)
        XCTAssertNil(state.etag)
        XCTAssertEqual(state.deviceID, "dev-b")

        XCTAssertEqual(ReviewerPollTestProtocol.paths, Array(repeating: "GET /v1/sessions/reviewer", count: 5))
        XCTAssertEqual(ReviewerPollTestProtocol.ifNoneMatchValues, [nil, #"W/"rev-v1""#, #"W/"rev-v1""#, #"W/"rev-v2""#, nil])
    }

    func testWorkReviewerCompactMinimumTapHeightMeetsMinimumRowHeight() {
        XCTAssertEqual(LAAWorkReviewer.minimumTapHeight(compact: true), LAASpacing.minimumRowHeight)
        XCTAssertEqual(LAAWorkReviewer.minimumTapHeight(compact: false), LAASpacing.minimumRowHeight)
        #if !targetEnvironment(macCatalyst)
        XCTAssertGreaterThanOrEqual(LAAWorkReviewer.minimumTapHeight(compact: true), 44)
        #endif
    }

    func testPlanSubtabDesktopSelectionReconcilesEscapePreferredAndStepping() {
        // Initial load prefers the selected day's first occurrence when present.
        XCTAssertEqual(
            LAATodaySubtabDesktopSelection.reconcile(
                current: nil,
                availableIDs: ["p1", "p2", "p3"],
                preferredID: "p2",
                navigableIDs: ["p1", "p2", "p3"],
                userCleared: false
            ),
            "p2"
        )
        // Falls back to first navigable item when preferredID is absent.
        XCTAssertEqual(
            LAATodaySubtabDesktopSelection.reconcile(
                current: nil,
                availableIDs: ["p1", "p2"],
                preferredID: "missing",
                navigableIDs: ["p1", "p2"],
                userCleared: false
            ),
            "p1"
        )
        // Explicit Escape/Close stays cleared across subsequent refreshes.
        XCTAssertNil(
            LAATodaySubtabDesktopSelection.reconcile(
                current: nil,
                availableIDs: ["p1", "p2"],
                preferredID: "p1",
                navigableIDs: ["p1", "p2"],
                userCleared: true
            )
        )
        // Keeps a valid selection even when hidden inside a collapsed Done section.
        XCTAssertEqual(
            LAATodaySubtabDesktopSelection.reconcile(
                current: "g_done",
                availableIDs: ["g1", "g_done"],
                navigableIDs: ["g1"],
                userCleared: false
            ),
            "g_done"
        )
        // Deleted selection advances to the first navigable item, or nil when empty.
        XCTAssertEqual(
            LAATodaySubtabDesktopSelection.reconcile(
                current: "p_deleted",
                availableIDs: ["p2", "p3"],
                navigableIDs: ["p2", "p3"],
                userCleared: false
            ),
            "p2"
        )
        XCTAssertNil(
            LAATodaySubtabDesktopSelection.reconcile(
                current: "p_last",
                availableIDs: [],
                navigableIDs: [],
                userCleared: false
            )
        )
        // Arrow stepping deduplicates, starts cleanly from nil, and clamps at bounds.
        XCTAssertEqual(LAATodaySubtabDesktopSelection.step(current: nil, navigableIDs: ["a", "a", "b", "c"], delta: 1), "a")
        XCTAssertEqual(LAATodaySubtabDesktopSelection.step(current: nil, navigableIDs: ["a", "b", "c"], delta: -1), "c")
        XCTAssertEqual(LAATodaySubtabDesktopSelection.step(current: "a", navigableIDs: ["a", "a", "b", "c"], delta: 1), "b")
        XCTAssertEqual(LAATodaySubtabDesktopSelection.step(current: "a", navigableIDs: ["a", "b"], delta: -1), "a")
        XCTAssertEqual(LAATodaySubtabDesktopSelection.step(current: "c", navigableIDs: ["a", "b", "c"], delta: 1), "c")
        XCTAssertNil(LAATodaySubtabDesktopSelection.step(current: nil, navigableIDs: [], delta: 1))
        // Return re-opens preferred or first item after Escape and is a no-op when already selected.
        XCTAssertEqual(
            LAATodaySubtabDesktopSelection.returnSelection(current: nil, preferredID: "b", navigableIDs: ["a", "b"]),
            "b"
        )
        XCTAssertEqual(
            LAATodaySubtabDesktopSelection.returnSelection(current: nil, preferredID: nil, navigableIDs: ["a", "b"]),
            "a"
        )
        XCTAssertNil(
            LAATodaySubtabDesktopSelection.returnSelection(current: "a", preferredID: "b", navigableIDs: ["a", "b"])
        )
        XCTAssertNil(
            LAATodaySubtabDesktopSelection.returnSelection(current: nil, navigableIDs: [])
        )
    }

    func testPlanSubtabsMacCommandsGateModalsAndLoading() {
        let paymentsReady = LAATodayPaymentsView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertTrue(paymentsReady.canCreate)
        XCTAssertTrue(paymentsReady.canReload)
        let paymentsModal = LAATodayPaymentsView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: true, create: {}, reload: {}
        )
        XCTAssertFalse(paymentsModal.canCreate)
        XCTAssertFalse(paymentsModal.canReload)
        let paymentsLoading = LAATodayPaymentsView.macCommands(
            paired: true, canCreate: true, loading: true, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(paymentsLoading.canCreate)
        XCTAssertFalse(paymentsLoading.canReload)
        let paymentsUnpaired = LAATodayPaymentsView.macCommands(
            paired: false, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(paymentsUnpaired.canCreate)
        XCTAssertFalse(paymentsUnpaired.canReload)

        let routineReady = LAATodayRoutineView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertTrue(routineReady.canCreate)
        XCTAssertTrue(routineReady.canReload)
        let routineModal = LAATodayRoutineView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: true, create: {}, reload: {}
        )
        XCTAssertFalse(routineModal.canCreate)
        XCTAssertFalse(routineModal.canReload)
        let routineLoading = LAATodayRoutineView.macCommands(
            paired: true, canCreate: true, loading: true, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(routineLoading.canCreate)
        XCTAssertFalse(routineLoading.canReload)
        let routineUnpaired = LAATodayRoutineView.macCommands(
            paired: false, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(routineUnpaired.canCreate)
        XCTAssertFalse(routineUnpaired.canReload)

        let goalsReady = LAATodayGoalsView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertTrue(goalsReady.canCreate)
        XCTAssertTrue(goalsReady.canReload)
        let goalsReadOnly = LAATodayGoalsView.macCommands(
            paired: true, canCreate: false, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(goalsReadOnly.canCreate)
        XCTAssertTrue(goalsReadOnly.canReload)
        let goalsModal = LAATodayGoalsView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: true, create: {}, reload: {}
        )
        XCTAssertFalse(goalsModal.canCreate)
        XCTAssertFalse(goalsModal.canReload)
        let goalsLoading = LAATodayGoalsView.macCommands(
            paired: true, canCreate: true, loading: true, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(goalsLoading.canCreate)
        XCTAssertFalse(goalsLoading.canReload)
        let goalsUnpaired = LAATodayGoalsView.macCommands(
            paired: false, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(goalsUnpaired.canCreate)
        XCTAssertFalse(goalsUnpaired.canReload)

        let alignReady = LAATodayAlignmentView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertTrue(alignReady.canCreate)
        XCTAssertTrue(alignReady.canReload)
        let alignModal = LAATodayAlignmentView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: true, create: {}, reload: {}
        )
        XCTAssertFalse(alignModal.canCreate)
        XCTAssertFalse(alignModal.canReload)
        let alignUnpaired = LAATodayAlignmentView.macCommands(
            paired: false, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(alignUnpaired.canCreate)
        XCTAssertFalse(alignUnpaired.canReload)
        let alignLoading = LAATodayAlignmentView.macCommands(
            paired: true, canCreate: true, loading: true, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(alignLoading.canCreate)
        XCTAssertFalse(alignLoading.canReload)
        let alignReadOnly = LAATodayAlignmentView.macCommands(
            paired: true, canCreate: false, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(alignReadOnly.canCreate)
        XCTAssertTrue(alignReadOnly.canReload)
    }

    func testPlanScheduleMacCommandsAndPostLoadListFocus() {
        var created = 0
        var reloaded = 0
        let ready = LAATodayDesktopView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: false,
            create: { created += 1 }, reload: { reloaded += 1 }
        )
        XCTAssertTrue(ready.canCreate)
        XCTAssertTrue(ready.canReload)
        XCTAssertEqual(ready.newTitle, LAACopy.Today.addEvent)
        XCTAssertEqual(ready.newShortcut, "n")
        XCTAssertEqual(ready.newModifiers, [.command, .shift])
        ready.create()
        ready.reload()
        XCTAssertEqual(created, 1)
        XCTAssertEqual(reloaded, 1)

        let readOnly = LAATodayDesktopView.macCommands(
            paired: true, canCreate: false, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(readOnly.canCreate)
        XCTAssertTrue(readOnly.canReload)

        let loading = LAATodayDesktopView.macCommands(
            paired: true, canCreate: true, loading: true, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(loading.canCreate)
        XCTAssertFalse(loading.canReload)

        let unpaired = LAATodayDesktopView.macCommands(
            paired: false, canCreate: true, loading: false, modalPresented: false, create: {}, reload: {}
        )
        XCTAssertFalse(unpaired.canCreate)
        XCTAssertFalse(unpaired.canReload)

        let modal = LAATodayDesktopView.macCommands(
            paired: true, canCreate: true, loading: false, modalPresented: true, create: {}, reload: {}
        )
        XCTAssertFalse(modal.canCreate)
        XCTAssertFalse(modal.canReload)

        // B1: cancellable, generation-guarded deferred focus state machine.
        var focus = LAATodayDesktopView.ScheduleFocusState()
        XCTAssertNil(focus.transition(loaded: false, loading: true, modalPresented: false))
        XCTAssertTrue(focus.needsFocusClaim)

        // Cached-loaded refresh must wait until loading completes before claiming.
        XCTAssertNil(focus.transition(loaded: true, loading: true, modalPresented: false))
        let initialToken = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(initialToken)
        if let initialToken {
            XCTAssertTrue(focus.applyQueuedClaim(token: initialToken, loaded: true, loading: false, modalPresented: false))
        }

        // Silent background refresh after focus was claimed must not reclaim focus.
        XCTAssertNil(focus.transition(loaded: true, loading: true, modalPresented: false))
        XCTAssertNil(focus.transition(loaded: true, loading: false, modalPresented: false))

        // Queued claim invalidated when modal opens before async tick executes.
        focus.requestClaim()
        let queuedBeforeModal = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(queuedBeforeModal)
        XCTAssertNil(focus.transition(loaded: true, loading: false, modalPresented: true))
        if let queuedBeforeModal {
            XCTAssertFalse(focus.applyQueuedClaim(token: queuedBeforeModal, loaded: true, loading: false, modalPresented: false))
        }

        // Dismissing the modal restores focus once.
        let restoreToken = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(restoreToken)
        if let restoreToken {
            XCTAssertTrue(focus.applyQueuedClaim(token: restoreToken, loaded: true, loading: false, modalPresented: false))
        }
        XCTAssertNil(focus.transition(loaded: true, loading: false, modalPresented: false))

        // B3: cancelled claim before execution does NOT consume pending intent.
        focus.requestClaim()
        let interruptedToken = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(interruptedToken)
        // Refresh starts before the queued task runs, cancelling it.
        XCTAssertNil(focus.transition(loaded: true, loading: true, modalPresented: false))
        XCTAssertTrue(focus.needsFocusClaim)
        // Refresh finishes -> claim is re-issued because intent was preserved.
        let afterRefreshToken = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(afterRefreshToken)
        if let interruptedToken, let afterRefreshToken {
            XCTAssertFalse(focus.applyQueuedClaim(token: interruptedToken, loaded: true, loading: false, modalPresented: false))
            XCTAssertTrue(focus.applyQueuedClaim(token: afterRefreshToken, loaded: true, loading: false, modalPresented: false))
        }

        // Duplicate eligible updates before first claim executes: second supersedes first and succeeds.
        focus.requestClaim()
        let firstDup = focus.transition(loaded: true, loading: false, modalPresented: false)
        let secondDup = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(firstDup)
        XCTAssertNotNil(secondDup)
        if let firstDup, let secondDup {
            XCTAssertFalse(focus.applyQueuedClaim(token: firstDup, loaded: true, loading: false, modalPresented: false))
            XCTAssertTrue(focus.applyQueuedClaim(token: secondDup, loaded: true, loading: false, modalPresented: false))
        }

        // Cancel invalidates a queued token (e.g., leaving Schedule or view disappeared).
        focus.requestClaim()
        let cancelledToken = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(cancelledToken)
        focus.cancel()
        if let cancelledToken {
            XCTAssertFalse(focus.applyQueuedClaim(token: cancelledToken, loaded: true, loading: false, modalPresented: false))
        }
        // B4: re-entering Schedule rearms claim even with unchanged cached payload.
        focus.requestClaim()
        let reentryToken = focus.transition(loaded: true, loading: false, modalPresented: false)
        XCTAssertNotNil(reentryToken)
        if let reentryToken {
            XCTAssertTrue(focus.applyQueuedClaim(token: reentryToken, loaded: true, loading: false, modalPresented: false))
        }

        // B2: detail modal tracking resists delayed disappear races across event switches.
        XCTAssertFalse(LAATodayDesktopView.effectiveModalPresented(parentModal: false, detailModalEventID: nil, selectedEventID: "ev-a"))
        XCTAssertTrue(LAATodayDesktopView.effectiveModalPresented(parentModal: true, detailModalEventID: nil, selectedEventID: "ev-a"))
        let modalA = LAATodayDesktopView.setDetailModal(current: nil, eventID: "ev-a", presented: true)
        XCTAssertEqual(modalA, "ev-a")
        XCTAssertTrue(LAATodayDesktopView.effectiveModalPresented(parentModal: false, detailModalEventID: modalA, selectedEventID: "ev-a"))
        XCTAssertFalse(LAATodayDesktopView.effectiveModalPresented(parentModal: false, detailModalEventID: modalA, selectedEventID: "ev-b"))
        let modalB = LAATodayDesktopView.setDetailModal(current: modalA, eventID: "ev-b", presented: true)
        let afterDelayedADisappear = LAATodayDesktopView.setDetailModal(current: modalB, eventID: "ev-a", presented: false)
        XCTAssertEqual(afterDelayedADisappear, "ev-b")
        XCTAssertNil(LAATodayDesktopView.setDetailModal(current: afterDelayedADisappear, eventID: "ev-b", presented: false))

        // 8 distinct keys across (loaded, loading, modalPresented).
        let keys = [false, true].flatMap { isLoaded in
            [false, true].flatMap { isLoading in
                [false, true].map { isModal in
                    LAATodayDesktopView.focusStateKey(loaded: isLoaded, loading: isLoading, modalPresented: isModal)
                }
            }
        }
        XCTAssertEqual(Set(keys).count, 8)
    }

    func testPlanScheduleFocusControllerCancelsQueuedClaimWhenModalOpens() async {
        let controller = LAATodayDesktopView.ScheduleFocusController()
        var claimed = 0
        var cleared = 0

        // Schedule claim when loaded and unobstructed, then open modal before it executes.
        let cancelledByModal = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        let modalTask = controller.update(loaded: true, loading: false, modalPresented: true, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await cancelledByModal?.value
        await modalTask?.value
        XCTAssertEqual(claimed, 0)
        XCTAssertEqual(cleared, 0)

        // Closing the modal restores focus once.
        let restored = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await restored?.value
        XCTAssertEqual(claimed, 1)

        // B3: queued claim interrupted by refresh still fires when refresh completes.
        controller.requestClaim()
        let interrupted = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        let refreshing = controller.update(loaded: true, loading: true, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await interrupted?.value
        await refreshing?.value
        XCTAssertEqual(claimed, 1)
        let afterRefresh = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await afterRefresh?.value
        XCTAssertEqual(claimed, 2)

        // B3: duplicate eligible updates before execution fire exactly once.
        controller.requestClaim()
        let dup1 = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        let dup2 = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await dup1?.value
        await dup2?.value
        XCTAssertEqual(claimed, 3)

        // B4: cancel an in-flight pending claim on departure, then re-enter with same cached payload.
        controller.requestClaim()
        let departing = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        controller.cancel()
        await departing?.value
        XCTAssertEqual(claimed, 3)

        controller.requestClaim()
        let reentry = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await reentry?.value
        XCTAssertEqual(claimed, 4)

        // Unloading clears focus and suppresses stale claims.
        let unloaded = controller.update(loaded: false, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await unloaded?.value
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(claimed, 4)

        // Both Day/Week callback orderings succeed without dropping the claim.
        controller.requestClaim() // mode change first
        let orderA1 = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        let orderA2 = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 }) // initial: true second
        await orderA1?.value
        await orderA2?.value
        XCTAssertEqual(claimed, 5)

        let orderB1 = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 }) // initial: true first
        controller.requestClaim() // mode change second
        let orderB2 = controller.update(loaded: true, loading: false, modalPresented: false, onClear: { cleared += 1 }, onClaim: { claimed += 1 })
        await orderB1?.value
        await orderB2?.value
        XCTAssertEqual(claimed, 6)
    }

    func testFocusAlignmentMacScrollAnchorsAreUniqueAndDeterministic() {
        XCTAssertEqual(LAATodayAlignmentView.rowScrollID("aln_1"), "laa.today.alignment.row.aln_1")
        XCTAssertNotEqual(LAATodayAlignmentView.rowScrollID("aln_1"), LAATodayAlignmentView.topAnchorID())
        XCTAssertEqual(LAATodayAlignmentView.topAnchorID(), "laa.today.alignment.top")
    }

    func testPlanRoutineTimelineTicksOnlyWhenOnScreenAndGuardsStaleLoads() {
        // Mac off-screen pauses the 60 s routine timeline timer; unfocused visible stays live.
        XCTAssertTrue(LAATodayRoutineView.shouldTickTimeline(scenePhase: .active, isOnScreen: true, desktop: true))
        XCTAssertTrue(LAATodayRoutineView.shouldTickTimeline(scenePhase: .inactive, isOnScreen: true, desktop: true))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(scenePhase: .active, isOnScreen: false, desktop: true))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(scenePhase: .inactive, isOnScreen: false, desktop: true))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(scenePhase: .background, isOnScreen: true, desktop: true))

        // Out-of-order Routine tag switch responses must never overwrite a newer active tag.
        XCTAssertTrue(
            LAATodayRoutineStore.shouldApplyLoadResponse(
                loadID: 3, latestLoadID: 3, requestedTagID: "holiday", currentTagID: "holiday", isCancelled: false
            )
        )
        XCTAssertFalse(
            LAATodayRoutineStore.shouldApplyLoadResponse(
                loadID: 2, latestLoadID: 3, requestedTagID: "holiday", currentTagID: "holiday", isCancelled: false
            )
        )
        XCTAssertFalse(
            LAATodayRoutineStore.shouldApplyLoadResponse(
                loadID: 3, latestLoadID: 3, requestedTagID: "weekday", currentTagID: "holiday", isCancelled: false
            )
        )
        XCTAssertFalse(
            LAATodayRoutineStore.shouldApplyLoadResponse(
                loadID: 3, latestLoadID: 3, requestedTagID: "holiday", currentTagID: "holiday", isCancelled: true
            )
        )

        // Payments refresh rejects stale or cancelled responses.
        XCTAssertTrue(LAATodayPaymentsStore.shouldApplyLoadResponse(loadID: 4, latestLoadID: 4, isCancelled: false))
        XCTAssertFalse(LAATodayPaymentsStore.shouldApplyLoadResponse(loadID: 3, latestLoadID: 4, isCancelled: false))
        XCTAssertFalse(LAATodayPaymentsStore.shouldApplyLoadResponse(loadID: 4, latestLoadID: 4, isCancelled: true))

        // Routine navigable IDs keep timed items first followed by flexible items without duplicates.
        XCTAssertEqual(
            LAATodayRoutineView.navigableRoutineIDs(timedIDs: ["r1", "r2"], flexibleIDs: ["r2", "r3"]),
            ["r1", "r2", "r3"]
        )
    }

    func testPlanGoalsNavigableIDsRespectDoneExpansion() {
        let inputs: [LAATodayGoalsTimelineGoalInput] = [
            .init(id: "g_overdue", title: "Overdue", targetDate: "2026-12-01", status: .adopted, horizon: .short),
            .init(id: "g_short", title: "Short", targetDate: "2026-12-20", status: .adopted, horizon: .short),
            .init(id: "g_any", title: "Anytime", targetDate: nil, status: .adopted, horizon: .mid, explicitHorizon: true),
            .init(id: "g_done", title: "Done", targetDate: "2026-12-10", status: .completed, horizon: .short),
        ]
        let layout = LAATodayGoalsTimelineLayout.layout(today: "2026-12-14", goals: inputs, metrics: .mac)
        XCTAssertEqual(layout.orderedGoalIDs, ["g_overdue", "g_short", "g_any", "g_done"])
        XCTAssertEqual(
            LAATodayGoalsView.navigableGoalIDs(for: layout, doneExpanded: false),
            ["g_overdue", "g_short", "g_any"]
        )
        XCTAssertEqual(
            LAATodayGoalsView.navigableGoalIDs(for: layout, doneExpanded: true),
            ["g_overdue", "g_short", "g_any", "g_done"]
        )
    }

    func testAllStaffFollowupDesktopSelectionHandlesReconcileEscapeSteppingAndDetailConsistency() {
        // Initial reconcile selects first visible item; valid selection is retained.
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.reconcile(
                current: nil,
                navigableIDs: ["req-1", "req-2", "req-3"],
                userCleared: false
            ),
            "req-1"
        )
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.reconcile(
                current: "req-2",
                navigableIDs: ["req-1", "req-2", "req-3"],
                userCleared: false
            ),
            "req-2"
        )
        // Explicit Escape stays cleared across store refreshes until user selects or changes tab.
        XCTAssertNil(
            LAAAllStaffFollowupDesktopSelection.reconcile(
                current: nil,
                navigableIDs: ["req-1", "req-2"],
                userCleared: true
            )
        )
        // Closing/removing the selected item advances to the next available visible item, or nil if empty.
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.reconcile(
                current: "req-closed",
                navigableIDs: ["req-2", "req-3"],
                userCleared: false
            ),
            "req-2"
        )
        XCTAssertNil(
            LAAAllStaffFollowupDesktopSelection.reconcile(
                current: "req-last",
                navigableIDs: [],
                userCleared: false
            )
        )
        // Up/Down stepping deduplicates, starts from first (Down) or last (Up) after Escape, and clamps at bounds.
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.step(current: nil, navigableIDs: ["req-1", "req-1", "req-2", "req-3"], delta: 1),
            "req-1"
        )
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.step(current: nil, navigableIDs: ["req-1", "req-2", "req-3"], delta: -1),
            "req-3"
        )
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.step(current: "req-1", navigableIDs: ["req-1", "req-1", "req-2", "req-3"], delta: 1),
            "req-2"
        )
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.step(current: "req-1", navigableIDs: ["req-1", "req-2"], delta: -1),
            "req-1"
        )
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.step(current: "req-3", navigableIDs: ["req-1", "req-2", "req-3"], delta: 1),
            "req-3"
        )
        XCTAssertNil(
            LAAAllStaffFollowupDesktopSelection.step(current: nil, navigableIDs: [], delta: 1)
        )
        // Return re-opens the first visible item only when selection was cleared.
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.returnSelection(current: nil, navigableIDs: ["req-1", "req-2"]),
            "req-1"
        )
        XCTAssertNil(
            LAAAllStaffFollowupDesktopSelection.returnSelection(current: "req-2", navigableIDs: ["req-1", "req-2"])
        )
        XCTAssertNil(
            LAAAllStaffFollowupDesktopSelection.returnSelection(current: nil, navigableIDs: [])
        )
        // Detail resolution strictly requires membership in the active tab's visible rows.
        XCTAssertEqual(
            LAAAllStaffFollowupDesktopSelection.resolvedDetailID(current: "req-2", navigableIDs: ["req-1", "req-2"]),
            "req-2"
        )
        XCTAssertNil(
            LAAAllStaffFollowupDesktopSelection.resolvedDetailID(current: "req-other-tab", navigableIDs: ["req-1", "req-2"])
        )
        XCTAssertNotEqual(
            LAAAllStaffFollowupDesktopSelection.rowScrollID("req-1"),
            LAAAllStaffFollowupDesktopSelection.rowScrollID("req-2")
        )
    }

    func testDriveDesktopNavigationPartitionsOrdersStepsReturnsAndEscapes() throws {
        func makeEntry(id: String, name: String, mimeType: String, kind: String) throws -> LAADriveListingItem {
            let json = """
            {
              "id": "\(id)",
              "name": "\(name)",
              "mimeType": "\(mimeType)",
              "kind": "\(kind)",
              "size": 1024,
              "modifiedAt": "2026-12-14T00:00:00Z"
            }
            """
            return try JSONDecoder().decode(LAADriveListingItem.self, from: Data(json.utf8))
        }

        let doc = try makeEntry(id: "doc-1", name: "Spec.pdf", mimeType: "application/pdf", kind: "file")
        let img = try makeEntry(id: "img-1", name: "Hero.png", mimeType: "image/png", kind: "image")
        let folder = try makeEntry(id: "dir-1", name: "Brand", mimeType: "application/vnd.google-apps.folder", kind: "folder")
        let vid = try makeEntry(id: "vid-1", name: "Cut.mp4", mimeType: "video/mp4", kind: "video")
        let dupFolder = try makeEntry(id: "dir-1", name: "Brand", mimeType: "application/vnd.google-apps.folder", kind: "folder")

        // Grid order matches rendered sections: folders -> media grid -> non-media files (deduplicated).
        let grid = LAADriveDesktopNavigation.partition([doc, img, folder, vid, dupFolder], isGrid: true)
        XCTAssertEqual(grid.folders.map(\.id), ["dir-1"])
        XCTAssertEqual(grid.gridMedia.map(\.id), ["img-1", "vid-1"])
        XCTAssertEqual(grid.listFiles.map(\.id), ["doc-1"])
        XCTAssertEqual(grid.ordered.map(\.id), ["dir-1", "img-1", "vid-1", "doc-1"])

        // List order matches rendered sections: folders -> all files in input order.
        let list = LAADriveDesktopNavigation.partition([doc, img, folder, vid], isGrid: false)
        XCTAssertEqual(list.folders.map(\.id), ["dir-1"])
        XCTAssertTrue(list.gridMedia.isEmpty)
        XCTAssertEqual(list.listFiles.map(\.id), ["doc-1", "img-1", "vid-1"])
        XCTAssertEqual(list.ordered.map(\.id), ["dir-1", "doc-1", "img-1", "vid-1"])

        let orderedIDs = list.ordered.map(\.id)

        // Stepping starts from first (Down) or last (Up) when unanchored, or anchors from account-scoped selectedID.
        XCTAssertEqual(
            LAADriveDesktopNavigation.step(currentKeyboardID: nil, selectedID: nil, account: .workspace, orderedIDs: orderedIDs, delta: 1),
            "dir-1"
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.step(currentKeyboardID: nil, selectedID: nil, account: .workspace, orderedIDs: orderedIDs, delta: -1),
            "vid-1"
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.step(currentKeyboardID: nil, selectedID: "workspace:doc-1", account: .workspace, orderedIDs: orderedIDs, delta: 1),
            "img-1"
        )
        // Cross-account selectedID is ignored as anchor.
        XCTAssertEqual(
            LAADriveDesktopNavigation.step(currentKeyboardID: nil, selectedID: "ultra:doc-1", account: .workspace, orderedIDs: orderedIDs, delta: 1),
            "dir-1"
        )
        // Explicit keyboard cursor overrides selectedID and clamps cleanly at ends.
        XCTAssertEqual(
            LAADriveDesktopNavigation.step(currentKeyboardID: "dir-1", selectedID: "workspace:img-1", account: .workspace, orderedIDs: orderedIDs, delta: -1),
            "dir-1"
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.step(currentKeyboardID: "vid-1", selectedID: nil, account: .workspace, orderedIDs: orderedIDs, delta: 1),
            "vid-1"
        )
        XCTAssertNil(
            LAADriveDesktopNavigation.step(currentKeyboardID: nil, selectedID: nil, account: .workspace, orderedIDs: [], delta: 1)
        )

        // Return activates the highlighted entry, or highlights the first entry if nothing is focused/selected.
        XCTAssertEqual(
            LAADriveDesktopNavigation.returnAction(currentKeyboardID: "dir-1", selectedID: nil, account: .workspace, orderedIDs: orderedIDs),
            .open("dir-1")
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.returnAction(currentKeyboardID: nil, selectedID: "workspace:img-1", account: .workspace, orderedIDs: orderedIDs),
            .open("img-1")
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.returnAction(currentKeyboardID: nil, selectedID: nil, account: .workspace, orderedIDs: orderedIDs),
            .highlight("dir-1")
        )
        XCTAssertNil(
            LAADriveDesktopNavigation.returnAction(currentKeyboardID: nil, selectedID: nil, account: .workspace, orderedIDs: [])
        )

        // Layered Escape priority: search -> keyboard focus -> parent folder/section -> nil.
        XCTAssertEqual(
            LAADriveDesktopNavigation.escapeAction(searchFocused: true, searchText: "logo", keyboardFocusedID: "dir-1", hasFolderTrail: true, sectionIsMy: false),
            .dismissSearch(clearText: true)
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.escapeAction(searchFocused: true, searchText: "", keyboardFocusedID: nil, hasFolderTrail: true, sectionIsMy: true),
            .dismissSearch(clearText: false)
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.escapeAction(searchFocused: false, searchText: "", keyboardFocusedID: "dir-1", hasFolderTrail: true, sectionIsMy: true),
            .clearKeyboardFocus
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.escapeAction(searchFocused: false, searchText: "", keyboardFocusedID: nil, hasFolderTrail: true, sectionIsMy: true),
            .navigateUp
        )
        XCTAssertEqual(
            LAADriveDesktopNavigation.escapeAction(searchFocused: false, searchText: "", keyboardFocusedID: nil, hasFolderTrail: false, sectionIsMy: false),
            .navigateUp
        )
        XCTAssertNil(
            LAADriveDesktopNavigation.escapeAction(searchFocused: false, searchText: "", keyboardFocusedID: nil, hasFolderTrail: false, sectionIsMy: true)
        )

        // Highlight exclusivity and focus reconciliation.
        XCTAssertTrue(LAADriveDesktopNavigation.isHighlighted(entryID: "dir-1", keyboardFocusedID: "dir-1", selectedID: "workspace:doc-1", account: .workspace))
        XCTAssertFalse(LAADriveDesktopNavigation.isHighlighted(entryID: "doc-1", keyboardFocusedID: "dir-1", selectedID: "workspace:doc-1", account: .workspace))
        XCTAssertTrue(LAADriveDesktopNavigation.isHighlighted(entryID: "doc-1", keyboardFocusedID: nil, selectedID: "workspace:doc-1", account: .workspace))
        XCTAssertEqual(LAADriveDesktopNavigation.reconcileFocus(currentKeyboardID: "img-1", orderedIDs: orderedIDs), "img-1")
        XCTAssertNil(LAADriveDesktopNavigation.reconcileFocus(currentKeyboardID: "gone", orderedIDs: orderedIDs))

        // ScrollViewReader anchor IDs and desktop-only auto-scroll target resolution.
        XCTAssertEqual(LAADriveDesktopNavigation.rowScrollID("dir-1"), "drive-item-dir-1")
        XCTAssertNotEqual(LAADriveDesktopNavigation.rowScrollID("dir-1"), LAADriveDesktopNavigation.rowScrollID("doc-1"))
        XCTAssertEqual(
            LAADriveDesktopNavigation.scrollTargetID(desktop: true, keyboardFocusedID: "vid-1", orderedIDs: orderedIDs),
            LAADriveDesktopNavigation.rowScrollID("vid-1")
        )
        XCTAssertNil(LAADriveDesktopNavigation.scrollTargetID(desktop: false, keyboardFocusedID: "vid-1", orderedIDs: orderedIDs))
        XCTAssertNil(LAADriveDesktopNavigation.scrollTargetID(desktop: true, keyboardFocusedID: nil, orderedIDs: orderedIDs))
        XCTAssertNil(LAADriveDesktopNavigation.scrollTargetID(desktop: true, keyboardFocusedID: "", orderedIDs: orderedIDs))
        XCTAssertNil(LAADriveDesktopNavigation.scrollTargetID(desktop: true, keyboardFocusedID: "missing", orderedIDs: orderedIDs))
    }

    func testDayTimelineTicksOnlyWhenOnScreenAndForeground() {
        // Mac Catalyst: ticks when on-screen (active or unfocused side-by-side), pauses when off-screen or background.
        XCTAssertTrue(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .active, isOnScreen: true, desktop: true))
        XCTAssertTrue(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .inactive, isOnScreen: true, desktop: true))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .active, isOnScreen: false, desktop: true))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .inactive, isOnScreen: false, desktop: true))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .background, isOnScreen: true, desktop: true))

        // iPhone: ticks only when scenePhase is active.
        XCTAssertTrue(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .active, isOnScreen: true, desktop: false))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .inactive, isOnScreen: true, desktop: false))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(scenePhase: .background, isOnScreen: true, desktop: false))
    }

    func testStudioDesktopNavigationCoversWorksAtelierEscapeAndReconciliation() {
        // Works visual order: pending requests first, then current page projects, deduplicated.
        let ordered = LAAStudioDesktopNavigation.worksSelections(
            pendingIDs: ["req-1", "req-1", "req-2"],
            projectIDs: ["work-a", "work-b", "work-a"]
        )
        XCTAssertEqual(ordered, [.request("req-1"), .request("req-2"), .work("work-a"), .work("work-b")])

        // Stepping from nil or off-page selection starts at first (Down) or last (Up), clamps at ends.
        XCTAssertEqual(LAAStudioDesktopNavigation.stepWorks(current: nil, in: ordered, delta: 1), .request("req-1"))
        XCTAssertEqual(LAAStudioDesktopNavigation.stepWorks(current: nil, in: ordered, delta: -1), .work("work-b"))
        XCTAssertEqual(LAAStudioDesktopNavigation.stepWorks(current: .work("other-page"), in: ordered, delta: 1), .request("req-1"))
        XCTAssertEqual(LAAStudioDesktopNavigation.stepWorks(current: .request("req-2"), in: ordered, delta: 1), .work("work-a"))
        XCTAssertEqual(LAAStudioDesktopNavigation.stepWorks(current: .request("req-1"), in: ordered, delta: -1), .request("req-1"))
        XCTAssertEqual(LAAStudioDesktopNavigation.stepWorks(current: .work("work-b"), in: ordered, delta: 1), .work("work-b"))
        XCTAssertNil(LAAStudioDesktopNavigation.stepWorks(current: nil, in: [], delta: 1))

        // Return opens first row when unselected or off-list, and is a no-op when already on a listed row.
        XCTAssertEqual(LAAStudioDesktopNavigation.returnWorksSelection(current: nil, in: ordered), .request("req-1"))
        XCTAssertEqual(LAAStudioDesktopNavigation.returnWorksSelection(current: .work("other-page"), in: ordered), .request("req-1"))
        XCTAssertNil(LAAStudioDesktopNavigation.returnWorksSelection(current: .work("work-a"), in: ordered))
        XCTAssertNil(LAAStudioDesktopNavigation.returnWorksSelection(current: nil, in: []))

        // ScrollViewReader target IDs are desktop-only and require membership.
        XCTAssertEqual(
            LAAStudioDesktopNavigation.scrollTargetID(desktop: true, selection: .request("req-1"), in: ordered),
            LAAStudioDesktopNavigation.scrollID(for: .request("req-1"))
        )
        XCTAssertEqual(
            LAAStudioDesktopNavigation.scrollTargetID(desktop: true, selection: .work("work-b"), in: ordered),
            LAAStudioDesktopNavigation.scrollID(for: .work("work-b"))
        )
        XCTAssertNotEqual(
            LAAStudioDesktopNavigation.scrollID(for: .request("same")),
            LAAStudioDesktopNavigation.scrollID(for: .work("same"))
        )
        XCTAssertNil(LAAStudioDesktopNavigation.scrollTargetID(desktop: false, selection: .work("work-a"), in: ordered))
        XCTAssertNil(LAAStudioDesktopNavigation.scrollTargetID(desktop: true, selection: .work("missing"), in: ordered))

        // Atelier recent keyboard stepping & Return.
        let pieces = ["piece-1", "piece-2"]
        XCTAssertEqual(LAAStudioDesktopNavigation.stepAtelierPiece(currentID: nil, in: pieces, delta: 1), "piece-1")
        XCTAssertEqual(LAAStudioDesktopNavigation.stepAtelierPiece(currentID: nil, in: pieces, delta: -1), "piece-2")
        XCTAssertEqual(LAAStudioDesktopNavigation.stepAtelierPiece(currentID: "piece-1", in: pieces, delta: 1), "piece-2")
        XCTAssertEqual(LAAStudioDesktopNavigation.stepAtelierPiece(currentID: "piece-2", in: pieces, delta: 1), "piece-2")
        XCTAssertEqual(LAAStudioDesktopNavigation.returnAtelierPiece(currentID: nil, in: pieces), "piece-1")
        XCTAssertNil(LAAStudioDesktopNavigation.returnAtelierPiece(currentID: "piece-1", in: pieces))

        // Atelier latest auto-selection preserves explicit Escape while following new pieces when open.
        XCTAssertEqual(
            LAAStudioDesktopNavigation.reconcileAtelierLatest(
                section: .atelier, currentDetail: nil, previousLatestID: nil, latestID: "piece-1", userCleared: false
            ),
            .piece("piece-1")
        )
        XCTAssertNil(
            LAAStudioDesktopNavigation.reconcileAtelierLatest(
                section: .atelier, currentDetail: nil, previousLatestID: nil, latestID: "piece-1", userCleared: true
            )
        )
        XCTAssertEqual(
            LAAStudioDesktopNavigation.reconcileAtelierLatest(
                section: .atelier, currentDetail: .piece("piece-1"), previousLatestID: "piece-1", latestID: "piece-2", userCleared: false
            ),
            .piece("piece-2")
        )
        XCTAssertEqual(
            LAAStudioDesktopNavigation.reconcileAtelierLatest(
                section: .works, currentDetail: .work("work-a"), previousLatestID: nil, latestID: "piece-1", userCleared: false
            ),
            .work("work-a")
        )

        // Live detail reconciliation clears vanished items without disturbing non-item details.
        XCTAssertEqual(
            LAAStudioDesktopNavigation.reconcileLiveDetail(.work("work-a"), pieceIDs: ["p1"], projectIDs: ["work-a"], requestIDs: ["req-1"]),
            .work("work-a")
        )
        XCTAssertNil(
            LAAStudioDesktopNavigation.reconcileLiveDetail(.work("gone"), pieceIDs: ["p1"], projectIDs: ["work-a"], requestIDs: ["req-1"])
        )
        XCTAssertNil(
            LAAStudioDesktopNavigation.reconcileLiveDetail(.request("gone"), pieceIDs: ["p1"], projectIDs: ["work-a"], requestIDs: ["req-1"])
        )
        XCTAssertNil(
            LAAStudioDesktopNavigation.reconcileLiveDetail(.piece("gone"), pieceIDs: ["p1"], projectIDs: ["work-a"], requestIDs: ["req-1"])
        )
        XCTAssertEqual(
            LAAStudioDesktopNavigation.reconcileLiveDetail(.piece("pending-gallery"), pieceIDs: nil, projectIDs: [], requestIDs: []),
            .piece("pending-gallery")
        )
        XCTAssertEqual(
            LAAStudioDesktopNavigation.reconcileLiveDetail(.create, pieceIDs: [], projectIDs: [], requestIDs: []),
            .create
        )
        XCTAssertEqual(
            LAAStudioDesktopNavigation.reconcileLiveDetail(.rules, pieceIDs: [], projectIDs: [], requestIDs: []),
            .rules
        )

        // Outer Escape handles Atelier/Works only when detail is non-nil, never intercepting Drive.
        XCTAssertTrue(LAAStudioDesktopNavigation.handlesOuterEscape(section: .works, detail: .work("work-a")))
        XCTAssertTrue(LAAStudioDesktopNavigation.handlesOuterEscape(section: .atelier, detail: .piece("p1")))
        XCTAssertFalse(LAAStudioDesktopNavigation.handlesOuterEscape(section: .works, detail: nil))
        XCTAssertFalse(LAAStudioDesktopNavigation.handlesOuterEscape(section: .drive, detail: .work("work-a")))
    }

    func testStudioMacCommandsRouteWorksNewRequestAndGateModals() {
        var focusedPrompt = 0
        var createdWork = 0
        var reloaded = 0

        let works = LAAStudioHomeView.macCommands(
            available: true,
            loading: false,
            supportsAtelier: true,
            section: .works,
            modalPresented: false,
            focusPrompt: { focusedPrompt += 1 },
            createWork: { createdWork += 1 },
            reload: { reloaded += 1 }
        )
        XCTAssertEqual(works.newTitle, LAACopy.Studio.newRequest)
        XCTAssertTrue(works.canCreate)
        XCTAssertTrue(works.canReload)
        works.create()
        XCTAssertEqual(createdWork, 1)
        XCTAssertEqual(focusedPrompt, 0)

        let worksWithoutAtelier = LAAStudioHomeView.macCommands(
            available: true,
            loading: false,
            supportsAtelier: false,
            section: .works,
            modalPresented: false,
            createWork: { createdWork += 1 },
            reload: {}
        )
        XCTAssertTrue(worksWithoutAtelier.canCreate)

        let modalBlocked = LAAStudioHomeView.macCommands(
            available: true,
            loading: false,
            supportsAtelier: true,
            section: .works,
            modalPresented: true,
            focusPrompt: { focusedPrompt += 1 },
            createWork: { createdWork += 1 },
            reload: { reloaded += 1 }
        )
        XCTAssertFalse(modalBlocked.canCreate)
        XCTAssertFalse(modalBlocked.canReload)
    }

    func testStudioThumbnailCacheIsolatesScopeAndRevisionAndClears() {
        let cache = LAAStudioThumbnailCache(countLimit: 8, totalCostLimit: 4 * 1024 * 1024)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let imgA = renderer.image { ctx in
            UIColor(LAAColor.link).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let imgB = renderer.image { ctx in
            UIColor(LAAColor.surface).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }

        cache.store(imgA, scope: "scope-1", revision: 1, path: "/api/studio/media/w1/a.png")
        cache.store(imgB, scope: "scope-2", revision: 1, path: "/api/studio/media/w1/a.png")

        XCTAssertTrue(cache.image(scope: "scope-1", revision: 1, path: "/api/studio/media/w1/a.png") === imgA)
        XCTAssertTrue(cache.image(scope: "scope-2", revision: 1, path: "/api/studio/media/w1/a.png") === imgB)
        XCTAssertNil(cache.image(scope: "scope-1", revision: 2, path: "/api/studio/media/w1/a.png"))

        cache.clear()
        XCTAssertNil(cache.image(scope: "scope-1", revision: 1, path: "/api/studio/media/w1/a.png"))
        XCTAssertNil(cache.image(scope: "scope-2", revision: 1, path: "/api/studio/media/w1/a.png"))
    }

    func testMacChatSearchToggleReconcileTargetAndLayeredEscape() {
        let rows = [
            LAAChatsRowID.group(LAAGroup.allStaffID),
            LAAChatsRowID.person("laa-monet"),
            LAAChatsRowID.person("laa-cto")
        ]

        // Closing Mac Chat search clears query so hidden filters never strand rows.
        let opened = LAAChatsListNavigation.toggledSearch(showSearch: false, query: "")
        XCTAssertTrue(opened.showSearch)
        XCTAssertEqual(opened.query, "")
        let closed = LAAChatsListNavigation.toggledSearch(showSearch: true, query: "ada")
        XCTAssertFalse(closed.showSearch)
        XCTAssertEqual(closed.query, "")

        // Reconciling drops stale focus IDs filtered out by search or refresh.
        XCTAssertEqual(LAAChatsListNavigation.reconciledFocus(current: rows[2], in: rows), rows[2])
        XCTAssertNil(LAAChatsListNavigation.reconciledFocus(current: LAAChatsRowID.person("laa-cfo"), in: rows))

        // Return prefers explicit keyboard focus, then selection, then first row while searching.
        XCTAssertEqual(LAAChatsListNavigation.targetToOpen(focused: rows[2], selected: rows[0], in: rows, searching: false), rows[2])
        XCTAssertEqual(LAAChatsListNavigation.targetToOpen(focused: nil, selected: rows[1], in: rows, searching: false), rows[1])
        XCTAssertNil(LAAChatsListNavigation.targetToOpen(focused: nil, selected: nil, in: rows, searching: false))
        XCTAssertEqual(LAAChatsListNavigation.targetToOpen(focused: nil, selected: nil, in: rows, searching: true), rows[0])
        XCTAssertEqual(
            LAAChatsListNavigation.targetToOpen(focused: LAAChatsRowID.person("gone"), selected: nil, in: rows, searching: true),
            rows[0]
        )

        // Layered Escape dismisses search first, then closes an open chat, else ignores.
        XCTAssertEqual(LAAChatsListNavigation.escapeAction(showSearch: true, query: "", hasOpenConversation: true), .dismissSearch)
        XCTAssertEqual(LAAChatsListNavigation.escapeAction(showSearch: false, query: "ada", hasOpenConversation: true), .dismissSearch)
        XCTAssertEqual(LAAChatsListNavigation.escapeAction(showSearch: false, query: "", hasOpenConversation: true), .closeConversation)
        XCTAssertEqual(LAAChatsListNavigation.escapeAction(showSearch: false, query: "", hasOpenConversation: false), .none)
    }

    func testMacChatCommandsAndCloseChatGateModalsAndOpenConversation() {
        var created = 0
        var searched = 0
        var reloaded = 0

        let active = LAAChatsContent.macCommands(
            canCreateGroup: true,
            modalPresented: false,
            create: { created += 1 },
            focusSearch: { searched += 1 },
            reload: { reloaded += 1 }
        )
        XCTAssertEqual(active.newTitle, LAACopy.chatsNewGroup)
        XCTAssertTrue(active.canCreate)
        XCTAssertTrue(active.canSearch)
        XCTAssertTrue(active.canReload)
        active.create()
        active.focusSearch()
        active.reload()
        XCTAssertEqual(created, 1)
        XCTAssertEqual(searched, 1)
        XCTAssertEqual(reloaded, 1)

        let modalBlocked = LAAChatsContent.macCommands(
            canCreateGroup: true,
            modalPresented: true,
            create: {},
            focusSearch: {},
            reload: {}
        )
        XCTAssertFalse(modalBlocked.canCreate)
        XCTAssertFalse(modalBlocked.canSearch)
        XCTAssertFalse(modalBlocked.canReload)

        let offlineCreate = LAAChatsContent.macCommands(
            canCreateGroup: false,
            modalPresented: false,
            create: {},
            focusSearch: {},
            reload: {}
        )
        XCTAssertFalse(offlineCreate.canCreate)
        XCTAssertTrue(offlineCreate.canSearch)
        XCTAssertTrue(offlineCreate.canReload)

        // View > Close Chat enables only when Chat holds an open, unobstructed conversation.
        XCTAssertTrue(LAAMacCloseChatCommand.isEnabled(activeSection: .chats, hasOpenConversation: true))
        XCTAssertFalse(LAAMacCloseChatCommand.isEnabled(activeSection: .chats, hasOpenConversation: false))
        XCTAssertFalse(LAAMacCloseChatCommand.isEnabled(activeSection: .work, hasOpenConversation: true))
        XCTAssertFalse(LAAMacCloseChatCommand.isEnabled(activeSection: .chats, hasOpenConversation: true, requiresLogin: true))
        XCTAssertFalse(LAAMacCloseChatCommand.isEnabled(activeSection: .chats, hasOpenConversation: true, modalPresented: true))
    }

    func testMacChatAllProfilesPollingPausesOffScreenAndResumesOnScreen() {
        XCTAssertTrue(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .active, isOnScreen: true, desktop: true, shown: true, connected: true, allProfilesOn: true
        ))
        // Unfocused but visible Mac window stays live; hidden/miniaturized/occluded pauses.
        XCTAssertTrue(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .inactive, isOnScreen: true, desktop: true, shown: true, connected: true, allProfilesOn: true
        ))
        XCTAssertFalse(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .active, isOnScreen: false, desktop: true, shown: true, connected: true, allProfilesOn: true
        ))
        XCTAssertFalse(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .background, isOnScreen: true, desktop: true, shown: true, connected: true, allProfilesOn: true
        ))
        XCTAssertFalse(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .active, isOnScreen: true, desktop: true, shown: false, connected: true, allProfilesOn: true
        ))
        XCTAssertFalse(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .active, isOnScreen: true, desktop: true, shown: true, connected: false, allProfilesOn: true
        ))
        XCTAssertFalse(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .active, isOnScreen: true, desktop: true, shown: true, connected: true, allProfilesOn: false
        ))
    }

    func testMacQuickSearchToggleEscapeAndFocusHandoff() {
        let router = LAASearchRouter()
        XCTAssertFalse(router.isPresented)
        router.toggle()
        XCTAssertTrue(router.isPresented)
        router.pendingHQDocID = "bf_doc"
        XCTAssertEqual(LAASearchKeyboard.escapeAction(hqDocPresented: true), .closeHQDoc)
        XCTAssertEqual(LAASearchKeyboard.escapeAction(hqDocPresented: false), .dismiss)
        router.toggle()
        XCTAssertFalse(router.isPresented)
        XCTAssertNil(router.pendingHQDocID)

        let items = [
            LAASearchResultItem(id: "s1", domain: .session, title: "Alpha", subtitle: "", snippet: "", ref: "S1", link: "laa://work/sessions/s1", updatedAt: nil, localOnly: false, restricted: false, score: 10),
            LAASearchResultItem(id: "d1", domain: .doc, title: "Beta", subtitle: "", snippet: "", ref: nil, link: "laa://brain/d1", updatedAt: nil, localOnly: false, restricted: false, score: 8),
        ]
        let fromField = LAASearchKeyboard.downArrowFromField(current: nil, in: items)
        XCTAssertEqual(fromField.selection, "s1")
        XCTAssertTrue(fromField.moveFocusToResults)
        let downInResults = LAASearchKeyboard.nextSelection(current: fromField.selection, in: items, delta: 1)
        XCTAssertEqual(downInResults, "d1")
        let backToFirst = LAASearchKeyboard.upArrowFromResults(current: downInResults, in: items)
        XCTAssertEqual(backToFirst.selection, "s1")
        XCTAssertFalse(backToFirst.returnFocusToField)
        let backToField = LAASearchKeyboard.upArrowFromResults(current: backToFirst.selection, in: items)
        XCTAssertNil(backToField.selection)
        XCTAssertTrue(backToField.returnFocusToField)
    }

    func testMacModalPresentedEnvironmentDefaultsFalseAndGatesBackgroundCommands() {
        var env = EnvironmentValues()
        XCTAssertFalse(env.laaMacModalPresented)
        env.laaMacModalPresented = true
        XCTAssertTrue(env.laaMacModalPresented)
    }

    func testWorkHubModalPropagationTasksLayeredEscapeAndPaneSplitBounds() {
        XCTAssertFalse(LAAWorkHub.effectiveMacModalPresented(parent: false, showPairing: false, hasUsagePresentation: false))
        XCTAssertTrue(LAAWorkHub.effectiveMacModalPresented(parent: true, showPairing: false, hasUsagePresentation: false))
        XCTAssertTrue(LAAWorkHub.effectiveMacModalPresented(parent: false, showPairing: true, hasUsagePresentation: false))
        XCTAssertTrue(LAAWorkHub.effectiveMacModalPresented(parent: false, showPairing: false, hasUsagePresentation: true))

        // Precomputed pane frame split bounds match minimumWidth/minimumHeight * 2 + gap.
        let wideFrame = CGRect(
            x: 0, y: 0,
            width: LAAWorkPaneArea.minimumWidth * 2 + LAAWorkPaneArea.gap,
            height: LAAWorkPaneArea.minimumHeight * 2 + LAAWorkPaneArea.gap - 1
        )
        let frames = ["p1": wideFrame]
        XCTAssertTrue(LAAWorkPaneArea.canSplit("p1", axis: .horizontal, canSplitLayout: true, size: wideFrame.size, frames: frames))
        XCTAssertFalse(LAAWorkPaneArea.canSplit("p1", axis: .vertical, canSplitLayout: true, size: wideFrame.size, frames: frames))
        XCTAssertFalse(LAAWorkPaneArea.canSplit("p1", axis: .horizontal, canSplitLayout: false, size: wideFrame.size, frames: frames))
        XCTAssertTrue(LAAWorkPaneArea.canSplit("p1", axis: .vertical, canSplitLayout: true, size: .zero, frames: [:]))
    }

    func testB5HiddenStateGatingAndB6AssetPackGuards() async {
        // B5: LAAMacShell and LAAUsageView stop polling when hidden/occluded even while scenePhase == .active.
        XCTAssertTrue(LAAMacShell.shouldPoll(scenePhase: .active, isOnScreen: true))
        XCTAssertTrue(LAAMacShell.shouldPoll(scenePhase: .inactive, isOnScreen: true))
        XCTAssertFalse(LAAMacShell.shouldPoll(scenePhase: .active, isOnScreen: false))
        XCTAssertFalse(LAAMacShell.shouldPoll(scenePhase: .background, isOnScreen: true))

        XCTAssertTrue(LAAUsageView.shouldPoll(automaticallyRefresh: true, scenePhase: .active, isOnScreen: true, desktop: true))
        XCTAssertFalse(LAAUsageView.shouldPoll(automaticallyRefresh: true, scenePhase: .active, isOnScreen: false, desktop: true))
        XCTAssertFalse(LAAUsageView.shouldPoll(automaticallyRefresh: false, scenePhase: .active, isOnScreen: true, desktop: true))
        XCTAssertFalse(LAAUsageView.shouldPoll(automaticallyRefresh: true, scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false))

        XCTAssertTrue(LAAStaffThinkingBadge.shouldAnimate(state: .thinking, reduceMotion: false, sceneActive: true, tabActive: true, visibleActive: true))
        XCTAssertFalse(LAAStaffThinkingBadge.shouldAnimate(state: .thinking, reduceMotion: false, sceneActive: true, tabActive: true, visibleActive: false))
        XCTAssertTrue(EnvironmentValues().laaVisibleActive)

        // B6: LAAAssetPackHost blocks simulator, XCTest, missing team ID, and unsupported host.
        XCTAssertTrue(LAAAssetPackHost.canAccessManager(supportsHost: true, simulator: false, environment: [:], hasTeamID: { true }))
        XCTAssertFalse(LAAAssetPackHost.canAccessManager(supportsHost: false, simulator: false, environment: [:], hasTeamID: { true }))
        XCTAssertFalse(LAAAssetPackHost.canAccessManager(supportsHost: true, simulator: true, environment: [:], hasTeamID: { true }))
        XCTAssertFalse(LAAAssetPackHost.canAccessManager(supportsHost: true, simulator: false, environment: ["XCTestConfigurationFilePath": "/x"], hasTeamID: { true }))
        XCTAssertFalse(LAAAssetPackHost.canAccessManager(supportsHost: true, simulator: false, environment: ["XCTestBundlePath": "/x"], hasTeamID: { true }))
        XCTAssertFalse(LAAAssetPackHost.canAccessManager(supportsHost: true, simulator: false, environment: [:], hasTeamID: { false }))

        // B6: LAAAssetPackDiagnostics once-gate, build-version dedup, network skip, header-only read.
        if #available(iOS 26.4, macOS 26.4, *) {
            let gate = LAAAssetPackDiagnostics.LaunchGate()
            let first = await gate.claim()
            let second = await gate.claim()
            XCTAssertTrue(first)
            XCTAssertFalse(second)

            XCTAssertTrue(LAAAssetPackDiagnostics.shouldRunForBuild("2612160200", completedVersion: nil))
            XCTAssertFalse(LAAAssetPackDiagnostics.shouldRunForBuild("2612160200", completedVersion: "2612160200"))
            XCTAssertTrue(LAAAssetPackDiagnostics.shouldRunForBuild("2612160201", completedVersion: "2612160200"))

            XCTAssertEqual(LAAAssetPackDiagnostics.ensureDownloadSkipReason(for: DeviceConditions(pathSatisfied: false)), "offline")
            XCTAssertEqual(LAAAssetPackDiagnostics.ensureDownloadSkipReason(for: DeviceConditions(lowPowerMode: true)), "lowPower")
            XCTAssertEqual(LAAAssetPackDiagnostics.ensureDownloadSkipReason(for: DeviceConditions(lowDataMode: true)), "lowData")
            XCTAssertEqual(LAAAssetPackDiagnostics.ensureDownloadSkipReason(for: DeviceConditions(expensivePath: true)), "metered")
            XCTAssertNil(LAAAssetPackDiagnostics.ensureDownloadSkipReason(for: DeviceConditions()))

            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ba-hdr-\(UUID().uuidString).bin")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try? Data([0x00, 0x01, 0x02, 0x03] + Array(repeating: UInt8(0xAA), count: 100)).write(to: tmp)
            let hdr = LAAAssetPackDiagnostics.sampleFileHeader(at: tmp)
            XCTAssertEqual(hdr?.size, 104)
            XCTAssertEqual(hdr?.prefixHex.count, 32) // 16 bytes -> 32 hex chars
        }

        // B6: StaffAssetResolver.isMascot covers post-unbundle asset pack URLs without matching unrelated paths.
        LAAResolvedStaffAssetPackPaths.shared.resetForTesting()
        let bundleRoot = URL(fileURLWithPath: "/tmp/fake-bundle", isDirectory: true)
        let extraRoot = URL(fileURLWithPath: "/tmp/extra-staff", isDirectory: true)
        let resolver = StaffAssetResolver(root: bundleRoot, additionalStaffRoots: [extraRoot])
        let packURL = URL(fileURLWithPath: "/private/var/mobile/Library/BackgroundAssets/pack1/staff/monet/monet-avatar-512.png")
        let unrelated = URL(fileURLWithPath: "/tmp/user-uploads/photo.png")
        XCTAssertTrue(resolver.isMascot(bundleRoot.appendingPathComponent("staff/monet/monet-avatar-512.png")))
        XCTAssertTrue(resolver.isMascot(extraRoot.appendingPathComponent("monet/monet-avatar-512.png")))
        XCTAssertFalse(resolver.isMascot(packURL))
        LAAResolvedStaffAssetPackPaths.shared.record(packURL)
        XCTAssertTrue(resolver.isMascot(packURL))
        XCTAssertFalse(resolver.isMascot(unrelated))
        LAAResolvedStaffAssetPackPaths.shared.resetForTesting()
    }
    func testWorkReviewerComputeFixturesAndFormattingOnMacCatalyst() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let failover = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "failover", now: now))
        let header = LAAWorkComputePresentation.header(compute: failover.snapshot.compute, now: now)
        XCTAssertEqual(header.googleFull.map(\.text).joined(), "Ultra 1 → 2")
        XCTAssertEqual(header.googleNarrow.map(\.text).joined(), "U1 → U2")
        XCTAssertEqual(header.webFull, "Web 19h")
        XCTAssertEqual(header.colabFull.map(\.text).joined(), "Colab U1 2/5 · U2 3/5")
        XCTAssertEqual(header.colabNarrow.map(\.text).joined(), "Colab U1 2 · U2 3")
        XCTAssertEqual(LAAWorkReviewerCopy.refsUnderReview(failover.sessions), ["S12", "S15"])
        let tally = LAAWorkReviewerTally(sessions: failover.sessions)
        XCTAssertEqual(LAAWorkReviewerCopy.headerLine2(
            snapshot: failover.snapshot, sessions: failover.sessions, tally: tally, now: now).full,
            "S12, S15 · 2m")
        XCTAssertEqual(LAAWorkComputePresentation.sessionsRow(
            failover.sessions, account: "ultra2", listLoaded: true), "Sessions 12")
        XCTAssertEqual(LAAWorkReviewerCopy.historyRows(failover.snapshot.events, now: now).map(\.text), [
            "検収を開始（2件）",
            "検収を完了（1件・1分45秒）",
            "アーカイブしました（1件）",
            "検収を完了（1件・38秒）",
        ])

        let attention = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "attention", now: now))
        let attentionTally = LAAWorkReviewerTally(sessions: attention.sessions)
        XCTAssertEqual(LAAWorkReviewerCopy.headerLine2(
            snapshot: attention.snapshot, sessions: attention.sessions, tally: attentionTally, now: now).full,
            "▲ Rework 1 · Decision 2")
        let rows = LAAWorkReviewerCopy.reviewRows(attention.sessions, now: now)
        XCTAssertEqual(rows.first?.id, "ses_fixture_s19")
        XCTAssertEqual(rows.first?.note, "判断が必要な項目を分離しました。残りの作業は別の担当で進められますが、今回の版を採用するかどうかは社長の判断です。")

        let limited = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "limited", now: now))
        let limitedHeader = LAAWorkComputePresentation.header(compute: limited.snapshot.compute, now: now)
        XCTAssertEqual(limitedHeader.googleFull.map(\.text).joined(), "Ultra Limited")
        XCTAssertEqual(limitedHeader.webFull, "Web Limited")

        let unknown = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "unknown", now: now))
        XCTAssertNil(unknown.snapshot.compute)
        XCTAssertTrue(LAAWorkComputePresentation.accessibilityValue(unknown.snapshot.compute, now: now).contains("未確認"))

        let after = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "after-1228", now: now))
        let afterHeader = LAAWorkComputePresentation.header(compute: after.snapshot.compute, now: now)
        XCTAssertEqual(afterHeader.googleFull.map(\.text).joined(), "Ultra 2")
        XCTAssertFalse(afterHeader.accessibilityValue.contains("Ultra 1"))
        XCTAssertFalse(afterHeader.accessibilityValue.contains("U1"))

        XCTAssertEqual(LAAWorkReviewerCopy.failureMessage("surface_truth_ios_unverified"), "iPhone版を確認できていません")
        XCTAssertEqual(LAAWorkReviewerCopy.failureMessage("surface_truth_missing_proof"), "依頼された画面の証跡がありません")
        XCTAssertEqual(LAAWorkReviewerCopy.failureMessage("unknown_code"), "そのほかの未達 1件")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra"), "Ultra 1")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra1"), "Ultra 1")
    }

}
#endif
