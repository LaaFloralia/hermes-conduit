#if LAA_BUILD
import LAAKit
import XCTest
import SwiftUI
@testable import Conduit

final class LAATodayCalendarTests: XCTestCase {
    // MARK: - Plan 3-Internal-Tab Shell & Habit / Focus Separation

    func testTodayDefinesExactlyThreeInternalSectionsWithoutHabitsOrFocus() {
        XCTAssertEqual(LAATodaySection.allCases, [.schedule, .payments, .routine])
        XCTAssertEqual(LAATodaySection.allCases.map(\.title), ["Schedule", "Payments", "Routine"])
        XCTAssertEqual(
            LAATodaySection.allCases.map(\.accessibilityIdentifier),
            [
                "laa.today.section.schedule",
                "laa.today.section.payments",
                "laa.today.section.routine",
            ]
        )
        XCTAssertNil(LAATodaySection(rawValue: "habits"))
        XCTAssertNil(LAATodaySection(rawValue: "goals"))
        XCTAssertNil(LAATodaySection(rawValue: "alignment"))
        XCTAssertFalse(LAACalendarMode.allCases.map(\.rawValue).contains("habits"))
        XCTAssertFalse(LAATab.destinations.map(\.rawValue).contains("habits"))
        XCTAssertFalse(LAATab.allCases.map(\.rawValue).contains("habits"))
    }

    func testTodayDeepLinkRoutingCoversDailySectionsAndDefersFocusAndHabits() {
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "laa://today")), .schedule)
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "hortensia://today")), .schedule)
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "laa://today/schedule")), .schedule)
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "laa://today/events/abc?calendar=primary")), .schedule)
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "laa://today/payments")), .payments)
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "laa://today/subscriptions")), .payments)
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "laa://today/routine")), .routine)
        XCTAssertEqual(LAATodaySection.section(for: URL(string: "laa://today/routines")), .routine)
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/goals")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/goal")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/alignment")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/plan")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/mind")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/principle")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/experience")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://today/habits")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://focus/goals")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "https://today/events/abc")))
        XCTAssertNil(LAATodaySection.section(for: URL(string: "laa://work/sessions")))
    }

    func testFloatingModeDockClearanceStaysAboveGlassTabBar() {
        XCTAssertEqual(LAATodayLayoutMetrics.modeDockVisualHeight, 40, accuracy: 0.01)
        XCTAssertEqual(LAATodayLayoutMetrics.modeDockHeight, LAAControl.IPhone.hitArea, accuracy: 0.01)
        XCTAssertEqual(LAATodayLayoutMetrics.modeDockBottomSpacing, LAASpace.s8, accuracy: 0.01)
        XCTAssertEqual(LAATodayLayoutMetrics.modeDockTopSpacing, LAASpace.s8, accuracy: 0.01)

        let expectedDockReserve = LAATodayLayoutMetrics.modeDockHeight
            + LAATodayLayoutMetrics.modeDockTopSpacing
            + LAATodayLayoutMetrics.modeDockBottomSpacing

        for safeBottom in [0.0, 20.0, 34.0] {
            let tabBarOnly = LAAGlassTabBarLayout.contentClearance(safeBottom: safeBottom)
            let withDock = LAATodayLayoutMetrics.combinedBottomClearance(
                safeBottom: safeBottom, barVisible: true, showsModeDock: true
            )
            let withoutDock = LAATodayLayoutMetrics.combinedBottomClearance(
                safeBottom: safeBottom, barVisible: true, showsModeDock: false
            )
            let dockOnly = LAATodayLayoutMetrics.combinedBottomClearance(
                safeBottom: safeBottom, barVisible: false, showsModeDock: true
            )
            XCTAssertEqual(withoutDock, tabBarOnly, accuracy: 0.01)
            XCTAssertEqual(dockOnly, expectedDockReserve, accuracy: 0.01)
            XCTAssertEqual(withDock - withoutDock, expectedDockReserve, accuracy: 0.01)
            XCTAssertGreaterThan(withDock, tabBarOnly + LAATodayLayoutMetrics.modeDockHeight)
            XCTAssertEqual(
                LAATodayLayoutMetrics.combinedBottomClearance(safeBottom: safeBottom, barVisible: false, showsModeDock: false),
                0, accuracy: 0.01
            )
        }
    }

    func testTodaySectionSelectorDividerAndTravelingLensIndexInvariants() {
        let items = LAATodaySection.allCases
        XCTAssertEqual(items.count, 3)

        // Divider is hidden at index 0, out of bounds, and adjacent to the active segment.
        XCTAssertFalse(LAATodaySectionSelector.showsDivider(before: 0, in: items, selection: .schedule))
        XCTAssertFalse(LAATodaySectionSelector.showsDivider(before: 1, in: items, selection: .schedule))
        XCTAssertTrue(LAATodaySectionSelector.showsDivider(before: 2, in: items, selection: .schedule))
        XCTAssertFalse(LAATodaySectionSelector.showsDivider(before: 3, in: items, selection: .schedule))

        XCTAssertFalse(LAATodaySectionSelector.showsDivider(before: 1, in: items, selection: .payments))
        XCTAssertFalse(LAATodaySectionSelector.showsDivider(before: 2, in: items, selection: .payments))

        XCTAssertTrue(LAATodaySectionSelector.showsDivider(before: 1, in: items, selection: .routine))
        XCTAssertFalse(LAATodaySectionSelector.showsDivider(before: 2, in: items, selection: .routine))

        // Traveling lens track index mapping across 3 equal segments (308pt width, 4pt inset -> 100pt slots).
        let width: CGFloat = 308
        XCTAssertEqual(LAATodaySectionSelector.sectionIndex(atX: -10, trackWidth: width), 0)
        XCTAssertEqual(LAATodaySectionSelector.sectionIndex(atX: 50, trackWidth: width), 0)
        XCTAssertEqual(LAATodaySectionSelector.sectionIndex(atX: 150, trackWidth: width), 1)
        XCTAssertEqual(LAATodaySectionSelector.sectionIndex(atX: 250, trackWidth: width), 2)
        XCTAssertEqual(LAATodaySectionSelector.sectionIndex(atX: 400, trackWidth: width), 2)
        XCTAssertEqual(LAATodaySectionSelector.sectionIndex(atX: .nan, trackWidth: width), 0)
        XCTAssertEqual(LAATodaySectionSelector.sectionIndex(atX: 50, trackWidth: 0), 0)
    }

    func testCalendarModeDockGlassEffectIDsAndTravelingLensSlotMath() {
        let slots = LAATodayCalendarModeDock.DockGlassSlot.allCases
        let ids = slots.map { LAATodayCalendarModeDock.glassEffectID(for: $0) }
        XCTAssertEqual(Set(ids).count, slots.count)
        XCTAssertEqual(LAATodayCalendarModeDock.glassEffectID(for: .agenda), "dock.agenda")
        XCTAssertEqual(LAATodayCalendarModeDock.glassEffectID(for: .period), "dock.period")
        XCTAssertEqual(LAATodayCalendarModeDock.glassEffectID(for: .today), "dock.today")

        // Spaced-track regression: 4 slots of 34pt, 2pt spacing, 4pt inset -> centers 21, 57, 93, 129.
        let slotWidth: CGFloat = 34
        let centers: [CGFloat] = [21, 57, 93, 129]
        for (expectedIndex, center) in centers.enumerated() {
            XCTAssertEqual(
                LAATodayCalendarModeDock.periodSlotIndex(atX: center, slotWidth: slotWidth),
                expectedIndex
            )
            XCTAssertEqual(
                LAATodayCalendarModeDock.periodLensCenterX(atX: center, slotWidth: slotWidth),
                center,
                accuracy: 0.01
            )
        }
        // Midpoint boundaries between slots sit at 39, 75, 111.
        XCTAssertEqual(LAATodayCalendarModeDock.periodSlotIndex(atX: 38.9, slotWidth: slotWidth), 0)
        XCTAssertEqual(LAATodayCalendarModeDock.periodSlotIndex(atX: 39.1, slotWidth: slotWidth), 1)
        XCTAssertEqual(LAATodayCalendarModeDock.periodSlotIndex(atX: 75.1, slotWidth: slotWidth), 2)
        XCTAssertEqual(LAATodayCalendarModeDock.periodSlotIndex(atX: 111.1, slotWidth: slotWidth), 3)

        // Past-edge drags rubber-band asymptotically inside edgeGiveFraction of one slot step.
        let step = slotWidth + LAATodayCalendarModeDock.periodSlotSpacing
        let maxGive = step * LAAGlassTravelingLens.edgeGiveFraction
        let leftEdge = LAATodayCalendarModeDock.periodLensCenterX(atX: -200, slotWidth: slotWidth)
        let rightEdge = LAATodayCalendarModeDock.periodLensCenterX(atX: 500, slotWidth: slotWidth)
        XCTAssertLessThan(leftEdge, centers[0])
        XCTAssertGreaterThan(leftEdge, centers[0] - maxGive)
        XCTAssertGreaterThan(rightEdge, centers[3])
        XCTAssertLessThan(rightEdge, centers[3] + maxGive)
    }

    @MainActor func testPhoneDockFitsWithoutShrinkingAnyTargetAndScrubsEverySlot() throws {
        typealias Dock = LAATodayCalendarModeDock
        for width: CGFloat in [320, 375, 390, 440] {
            let available = width - 2 * LAACanvas.iphone.marginCompact
            let layout = Dock.PhoneLayout(available: available)
            let track = CGSize(width: 4 * layout.slot + 2 * LAASpace.s4, height: LAAControl.IPhone.hitArea)
            XCTAssertGreaterThanOrEqual(layout.slot, 44)
            XCTAssertGreaterThanOrEqual(layout.today, 44)
            XCTAssertLessThanOrEqual(track.width + 2 * LAASpace.s8 + layout.today + LAAControl.IPhone.hitArea, available)
            for index in 0..<4 {
                let center = LAAGlassTravelingLens.centerX(ofIndex: index, itemWidth: layout.slot)
                for rtl in [false, true] {
                    let point = CGPoint(x: rtl ? track.width - center : center, y: track.height / 2)
                    let x = try XCTUnwrap(Dock.scrubX(location: point, translation: CGSize(width: 50, height: 7),
                                                      size: track, rtl: rtl))
                    XCTAssertEqual(Dock.periodSlotIndex(atX: x, slotWidth: layout.slot, spacing: 0), index)
                    XCTAssertEqual(Dock.periodLensCenterX(atX: x, slotWidth: layout.slot, spacing: 0), center, accuracy: 0.01)
                }
            }
        }
    }

    @MainActor func testPhoneDockCancelsVerticalAndOffTrackReleases() {
        let size = CGSize(width: 184, height: 44)
        let horizontal = CGSize(width: 120, height: 6)
        func x(_ point: CGPoint, translation: CGSize) -> CGFloat? {
            LAATodayCalendarModeDock.scrubX(location: point, translation: translation, size: size, rtl: false)
        }
        XCTAssertNil(x(CGPoint(x: 85, y: 36), translation: CGSize(width: 10, height: 15)))
        XCTAssertNil(x(CGPoint(x: 85, y: -24), translation: horizontal))
        XCTAssertNil(x(CGPoint(x: 222, y: 20), translation: horizontal))
        XCTAssertNil(x(CGPoint(x: -40, y: 20), translation: horizontal))
        XCTAssertEqual(x(CGPoint(x: 187, y: 20), translation: horizontal), 187)
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    @MainActor func testCalendarRailFitsAX5AndReducedAppearanceWithAndWithoutReturnButton() {
        for width: CGFloat in [320, 440] {
            let available = width - 2 * LAACanvas.iphone.marginCompact
            for size: DynamicTypeSize in [.large, .accessibility5] {
                for reduced in [false, true] {
                    let calendar = LAATodayCalendar()
                    calendar.selectMode(.day)
                    var bounds: [CGSize] = []
                    for date in [Date(), Date.distantFuture] {
                        calendar.selectedDate = date
                        let dock = LAATodayCalendarModeDock(calendar: calendar, onSelectMode: { _ in },
                            onToggleAgenda: {}, onJumpToday: {}, availableWidth: available)
                            .environment(\.laaDesktop, false)
                            .environment(\.colorScheme, reduced ? .dark : .light)
                            .dynamicTypeSize(size)
                            .laaAccessibility(reduceMotion: reduced, reduceTransparency: reduced)
                        let host = UIHostingController(rootView: dock)
                        let measured = host.sizeThatFits(in: CGSize(width: available, height: 200))
                        XCTAssertLessThanOrEqual(measured.width, available + 0.5)
                        XCTAssertGreaterThanOrEqual(measured.height, 44)
                        bounds.append(measured)
                    }
                    XCTAssertEqual(bounds[0].width, bounds[1].width, accuracy: 0.5)
                    XCTAssertEqual(bounds[0].height, bounds[1].height, accuracy: 0.5)
                }
            }
        }
    }
    #endif

    func testCalendarHeaderSwipeAndDesktopColumnChromeHelpers() {
        // Horizontal week-swipe requires horizontal dominance and threshold > 36pt.
        XCTAssertEqual(LAATodayCalendarHeaderCard.swipeStep(for: CGSize(width: -60, height: 10)), 1)
        XCTAssertEqual(LAATodayCalendarHeaderCard.swipeStep(for: CGSize(width: 60, height: -8)), -1)
        XCTAssertNil(LAATodayCalendarHeaderCard.swipeStep(for: CGSize(width: 24, height: 0)))
        XCTAssertNil(LAATodayCalendarHeaderCard.swipeStep(for: CGSize(width: -50, height: 50)))

        // Live drag visual offset clamps within bounds and collapses to 0 under Reduce Motion.
        let damped = LAATodayCalendarHeaderCard.weekSwipeVisualOffset(
            for: CGSize(width: 50, height: 0),
            reduceMotion: false
        )
        XCTAssertEqual(damped, 50 * LAATodayCalendarHeaderCard.weekSwipeDampingFactor, accuracy: 0.01)
        let clamped = LAATodayCalendarHeaderCard.weekSwipeVisualOffset(
            for: CGSize(width: -400, height: 0),
            reduceMotion: false
        )
        XCTAssertEqual(clamped, -LAATodayCalendarHeaderCard.weekSwipeMaxVisualOffset, accuracy: 0.01)
        XCTAssertEqual(
            LAATodayCalendarHeaderCard.weekSwipeVisualOffset(for: CGSize(width: 120, height: 0), reduceMotion: true),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            LAATodayCalendarHeaderCard.weekSwipeVisualOffset(for: CGSize(width: 40, height: 60), reduceMotion: false),
            0,
            accuracy: 0.001
        )

        // Mac Day split keeps readable timeline and detail column budgets at 1280pt and 900pt.
        let scale = LAAType.platformScale
        for width in [CGFloat(900) * scale, CGFloat(1280) * scale] {
            let timelineWidth = LAATodayDesktopView.timelineColumnWidth(available: width)
            XCTAssertGreaterThanOrEqual(timelineWidth, 340 * scale)
            XCTAssertGreaterThanOrEqual(width - timelineWidth, 280 * scale)
        }
    }

    @MainActor func testModularExtensionSlotsExposeIndependentLifecycleAndCreateGates() async {
        let bridge = LAABridgeSession(statusForTesting: .unpaired)
        let payments = LAATodayPaymentsStore()
        let routine = LAATodayRoutineStore()
        XCTAssertTrue(payments.canCreate)
        XCTAssertTrue(routine.canCreate)
        await payments.refresh(bridge: bridge)
        await routine.refresh(bridge: bridge)
        payments.reset()
        routine.reset()
        XCTAssertFalse(payments.isLoading)
        XCTAssertFalse(routine.isLoading)
        XCTAssertNil(payments.errorMessage)
        XCTAssertNil(routine.errorMessage)
    }

    // MARK: - Calendar Modes, Week Strip, Date Stepping & Mode Switching

    func testAgendaKeepsTodayAndOnlyFutureDaysWithEvents() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 11))!
        let future = calendar.date(byAdding: .day, value: 3, to: today)!
        let event = LAACalendarEvent(id: "later", title: "予定", start: future,
                                     end: future.addingTimeInterval(3600), allDay: false, location: nil)
        XCTAssertEqual(LAACalendarMode.agendaDays(events: [event], now: today, calendar: calendar), [today, future])
        XCTAssertEqual(LAACalendarMode.agendaDays(events: [], now: today, calendar: calendar), [today])
        XCTAssertEqual(LAACalendarMode.visibleModes, [.day, .week, .month, .year])
        XCTAssertEqual(LAACalendarMode.calendarModes.map(\.shortLabel), ["D", "W", "M", "Y"])
    }

    @MainActor func testTodayOpensOnCollectUIDayTimelineAndSwitchesModesCleanly() {
        let state = LAATodayCalendar()
        XCTAssertEqual(state.mode, .day)
        XCTAssertEqual(LAATodayCalendar(eventsForTesting: []).mode, .day)
        XCTAssertEqual(state.lastCalendarMode, .day)

        state.selectMode(.week)
        XCTAssertEqual(state.mode, .week)
        XCTAssertEqual(state.lastCalendarMode, .week)

        state.toggleAgendaList()
        XCTAssertEqual(state.mode, .list)
        XCTAssertEqual(state.lastCalendarMode, .week)

        state.toggleAgendaList()
        XCTAssertEqual(state.mode, .week)

        state.selectMode(.year)
        XCTAssertEqual(state.mode, .year)
        state.selectMode(.month)
        XCTAssertEqual(state.mode, .month)
    }

    @MainActor func testJumpToTodayAndIsViewingTodayFollowActiveModeGranularity() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 14)))
        let nextDay = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: now))
        let nextMonth = try XCTUnwrap(cal.date(byAdding: .month, value: 1, to: now))
        let nextYear = try XCTUnwrap(cal.date(byAdding: .year, value: 1, to: now))

        let state = LAATodayCalendar()
        state.selectedDate = now
        XCTAssertTrue(state.isViewingToday(now: now, calendar: cal))

        state.selectedDate = nextDay
        XCTAssertFalse(state.isViewingToday(now: now, calendar: cal))

        state.selectMode(.month)
        XCTAssertTrue(state.isViewingToday(now: now, calendar: cal))
        state.selectedDate = nextMonth
        XCTAssertFalse(state.isViewingToday(now: now, calendar: cal))

        state.selectMode(.year)
        state.selectedDate = nextYear
        XCTAssertFalse(state.isViewingToday(now: now, calendar: cal))

        state.jumpToToday(now: now, calendar: cal)
        XCTAssertTrue(state.isViewingToday(now: now, calendar: cal))
    }

    func testWeekDaysAndPeriodSteppingCoverAllModes() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let anchor = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 10)))

        let week = LAACalendarMode.weekDays(containing: anchor, calendar: cal)
        XCTAssertEqual(week.count, 7)
        XCTAssertTrue(week.contains { cal.isDate($0, inSameDayAs: anchor) })

        let grid = LAACalendarMode.monthGridDays(containing: anchor, calendar: cal)
        XCTAssertEqual(grid.count, 42)

        let nextWeek = LAACalendarMode.day.step(anchor, by: 1, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.day], from: anchor, to: nextWeek).day, 7)
        let prevMonth = LAACalendarMode.month.step(anchor, by: -1, calendar: cal)
        XCTAssertEqual(cal.component(.month, from: prevMonth), 11)
        let nextYear = LAACalendarMode.year.step(anchor, by: 1, calendar: cal)
        XCTAssertEqual(cal.component(.year, from: nextYear), 2027)
    }

    // MARK: - Day Timeline & Week Matrix Layout Engine

    func testTimelineLayoutSeparatesAllDayAndPacksOverlappingTimedEvents() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let day = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 4)))

        let allDay = LAACalendarEvent(id: "allday", title: "展示会", start: day,
                                      end: day.addingTimeInterval(86400), allDay: true, location: nil)
        let a = LAACalendarEvent(id: "a", title: "Standup",
                                 start: day.addingTimeInterval(10 * 3600),
                                 end: day.addingTimeInterval(11 * 3600), allDay: false, location: nil)
        let b = LAACalendarEvent(id: "b", title: "Design Review",
                                 start: day.addingTimeInterval(10.5 * 3600),
                                 end: day.addingTimeInterval(11.5 * 3600), allDay: false, location: nil)
        let c = LAACalendarEvent(id: "c", title: "Quick Sync",
                                 start: day.addingTimeInterval(16.5 * 3600),
                                 end: day.addingTimeInterval(16.75 * 3600), allDay: false, location: nil)

        let plan = LAATodayTimelineLayout.plan(events: [allDay, a, b, c], for: day, calendar: cal)
        XCTAssertEqual(plan.allDay.map(\.id), ["allday"])
        XCTAssertEqual(plan.timed.count, 3)

        let placedA = try XCTUnwrap(plan.timed.first { $0.id == "a" })
        let placedB = try XCTUnwrap(plan.timed.first { $0.id == "b" })
        let placedC = try XCTUnwrap(plan.timed.first { $0.id == "c" })

        XCTAssertEqual(placedA.columnCount, 2)
        XCTAssertEqual(placedB.columnCount, 2)
        XCTAssertNotEqual(placedA.column, placedB.column)
        XCTAssertEqual(placedC.columnCount, 1)
        XCTAssertEqual(placedC.column, 0)
        // 15-minute meeting stretches locally to keep at least 44pt height.
        XCTAssertGreaterThanOrEqual(placedC.height, LAATodayOverlapPacking.defaultMinBlockHeight)
    }

    func testTimelineLayoutCapsColumnsAndWrapsDenseClusters() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let day = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 7)))
        let events = (0..<5).map { idx in
            LAACalendarEvent(
                id: "dense-\(idx)",
                title: "重なり予定 \(idx)",
                start: day.addingTimeInterval(10 * 3600),
                end: day.addingTimeInterval(11 * 3600),
                allDay: false,
                location: nil
            )
        }
        let plan = LAATodayTimelineLayout.plan(events: events, for: day, calendar: cal, maxColumns: 2, canvasWidth: 344)
        XCTAssertEqual(plan.timed.count, 5)
        XCTAssertTrue(plan.timed.allSatisfy { $0.isWrapped && $0.columnCount <= 2 && $0.height >= 44 })
        for placed in plan.timed {
            XCTAssertGreaterThanOrEqual(placed.horizontalFrame(canvasWidth: 344).width, 150)
        }
    }

    func testTimelineNowIndicatorAndDefaultScrollHour() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let today = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 14, minute: 30)))
        let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: today))

        XCTAssertEqual(LAATodayTimelineLayout.nowMinutes(now: today, on: today, calendar: cal), 870)
        XCTAssertNil(LAATodayTimelineLayout.nowMinutes(now: today, on: tomorrow, calendar: cal))
        XCTAssertEqual(LAATodayTimelineLayout.defaultScrollHour(events: [], now: today, on: today, calendar: cal), 13)
        XCTAssertEqual(LAATodayTimelineLayout.defaultScrollHour(events: [], now: today, on: tomorrow, calendar: cal), 8)
    }

    func testWeekMatrixLayoutPositionsAndStacksOverlappingBars() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let day = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 4)))
        let first = LAACalendarEvent(id: "w1", title: "Morning",
                                     start: day.addingTimeInterval(9 * 3600),
                                     end: day.addingTimeInterval(11 * 3600), allDay: false, location: nil)
        let second = LAACalendarEvent(id: "w2", title: "Overlap",
                                      start: day.addingTimeInterval(10 * 3600),
                                      end: day.addingTimeInterval(12 * 3600), allDay: false, location: nil)
        let bars = LAATodayWeekMatrixLayout.bars(events: [first, second], for: day, calendar: cal)
        XCTAssertEqual(bars.count, 2)
        XCTAssertEqual(bars[0].laneCount, 2)
        XCTAssertNotEqual(bars[0].lane, bars[1].lane)
        XCTAssertGreaterThan(bars[0].endFraction, bars[0].startFraction)
    }

    // MARK: - Midnight Rollover, Encoding & Bridge Refresh Contracts

    @MainActor func testMidnightFollowsTodayAndPreservesBrowsedMonth() {
        let state = LAATodayCalendar()
        let today = Calendar.current.startOfDay(for: Date())
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        state.mode = .list
        state.selectedDate = today
        XCTAssertTrue(state.updateToday(now: tomorrow))
        XCTAssertEqual(state.selectedDate, tomorrow)
        XCTAssertFalse(state.updateToday(now: tomorrow.addingTimeInterval(3600)))
        state.mode = .month
        let past = Calendar.current.date(byAdding: .month, value: -1, to: today)!
        state.selectedDate = past
        XCTAssertTrue(state.updateToday(now: Calendar.current.date(byAdding: .day, value: 2, to: today)!))
        XCTAssertEqual(state.selectedDate, past)
    }

    func testCalendarEventPathStrictlyEncodesOpaqueIDs() throws {
        for id in ["invite@host", "part#name", "a+b", "a_b", "all@#+_/?%"] {
            let path = try LAACalendarRequest.eventPath(id: id, calendarID: id)
            let parts = try XCTUnwrap(URLComponents(string: path))
            let segment = String(parts.percentEncodedPath.dropFirst("/v1/calendar/events/".count))
            XCTAssertEqual(segment.removingPercentEncoding, id)
            XCTAssertFalse(segment.contains(where: { "/?# +@".contains($0) }))
            XCTAssertEqual(parts.queryItems?.first?.value, id)
            XCTAssertNil(parts.fragment)
            XCTAssertEqual(try LAACalendarRequest.eventPath(id: id), "/v1/calendar/events/" + segment)
        }
        for id in ["", String(repeating: "a", count: 1025)] {
            XCTAssertThrowsError(try LAACalendarRequest.eventPath(id: id))
            XCTAssertThrowsError(try LAACalendarRequest.eventPath(id: "valid", calendarID: id))
        }
    }

    func testEventsOverlappingMidnightAppearOnBothDays() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let event = LAACalendarEvent(id: "night", title: "Night", start: day.addingTimeInterval(-3600),
                                     end: day.addingTimeInterval(3600), allDay: false, location: nil)
        XCTAssertTrue(event.overlaps(start: day.addingTimeInterval(-86400), end: day))
        XCTAssertTrue(event.overlaps(start: day, end: day.addingTimeInterval(86400)))
        XCTAssertFalse(event.overlaps(start: event.end, end: event.end.addingTimeInterval(86400)))
    }
    func testSnapshotRoundTripPreservesCalendarFields() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let event = LAACalendarEvent(id: "event", title: "Meeting", start: now,
                                     end: now.addingTimeInterval(3600), allDay: false, location: "Office")
        let decoded = try JSONDecoder().decode([LAACalendarEvent].self, from: JSONEncoder().encode([event]))
        XCTAssertEqual(decoded.first?.id, "event")
        XCTAssertEqual(decoded.first?.start, now)
        XCTAssertEqual(decoded.first?.location, "Office")
    }
    func testGoogleAllDayUsesLocalMidnightAndExclusiveEnd() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let event = LAACalendarResponse.Event(id: "day", title: "連休", start: "2026-11-02", end: "2026-11-04", allDay: true, location: nil)
        let value = try event.value(calendar: calendar)
        XCTAssertEqual(calendar.component(.hour, from: value.start), 0)
        XCTAssertEqual(value.end.timeIntervalSince(value.start), 2 * 86400)
        XCTAssertFalse(value.overlaps(start: value.end, end: value.end.addingTimeInterval(86400)))
    }

    func testGoogleTimedEventsDecodeFractionalSecondsAndOffsets() throws {
        let event = LAACalendarResponse.Event(id: "timed", title: "打合せ", start: "2026-11-02T10:00:00.123+09:00",
            end: "2026-11-02T02:00:00.123Z", allDay: false, location: "会議室")
        let value = try event.value()
        XCTAssertEqual(value.end.timeIntervalSince(value.start), 3600, accuracy: 0.01)
        XCTAssertEqual(value.location, "会議室")
    }

    func testMalformedGoogleDatesAreRejected() {
        for date in ["bad", "2026-02-30"] {
            let event = LAACalendarResponse.Event(id: "bad", title: "Bad", start: date, end: "2026-11-04", allDay: true, location: nil)
            XCTAssertThrowsError(try event.value())
        }
    }

    @MainActor func testRequestIncludesSevenLocalDaysAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 12))!
        let path = LAATodayCalendar.requestPath(now: now, calendar: calendar)
        let items = try XCTUnwrap(URLComponents(string: path)?.queryItems)
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: items.first { $0.name == "start" }!.value!))
        let end = try XCTUnwrap(formatter.date(from: items.first { $0.name == "end" }!.value!))
        XCTAssertEqual(calendar.component(.hour, from: start), 0)
        XCTAssertEqual(calendar.component(.hour, from: end), 0)
        XCTAssertEqual(end.timeIntervalSince(start), 7 * 86400 + 3600)
    }

    @MainActor func testUnpairedNeverReportsAnEmptyCalendar() async {
        let state = LAATodayCalendar()
        await state.refresh(bridge: LAABridgeSession(statusForTesting: .unpaired))
        XCTAssertFalse(state.loaded)
        XCTAssertFalse(state.isLoading)
        XCTAssertTrue(state.errorMessage?.contains("Disconnected") == true || state.errorMessage?.contains("Mac") == true)
    }

    @MainActor func testConnectionErrorsHaveDistinctActionableCopy() {
        let codes = ["calendar_not_configured", "calendar_auth_required", "calendar_access_denied", "calendar_not_found"]
        let messages = codes.map { code in
            LAATodayCalendar.message(for: LAABridgeHTTPError(status: 503, code: code, message: "secret upstream detail",
                retryable: false, details: nil, requestId: nil, currentETag: nil))
        }
        XCTAssertEqual(Set(messages).count, codes.count)
        XCTAssertFalse(messages.joined().contains("secret"))
    }

    func testWidgetSnapshotExpiresWithoutPretendingThereAreNoEvents() {
        let now = Date()
        let snapshot = LAACalendarSnapshot(updatedAt: now, events: [])
        XCTAssertTrue(snapshot.isFresh(at: now.addingTimeInterval(3599)))
        XCTAssertFalse(snapshot.isFresh(at: now.addingTimeInterval(3600)))
        XCTAssertFalse(snapshot.isFresh(at: now.addingTimeInterval(-1)))
    }

    @MainActor func testSuccessfulReadThenFailureKeepsSavedEventsWithFailureReason() async {
        let state = LAATodayCalendar()
        await state.refresh(isPaired: true) {
            LAACalendarResponse(items: [.init(id: "one", title: "打合せ", start: "2026-11-02T10:00:00+09:00",
                end: "2026-11-02T11:00:00+09:00", allDay: false, location: "オンライン")])
        }
        XCTAssertTrue(state.loaded)
        XCTAssertEqual(state.events.first?.title, "打合せ")
        await state.refresh(isPaired: true) { throw URLError(.notConnectedToInternet) }
        XCTAssertTrue(state.loaded)
        XCTAssertEqual(state.events.first?.title, "打合せ")
        XCTAssertNotNil(state.errorMessage)
    }

    @MainActor func testOlderReadCannotRepopulateAfterUnpairing() async {
        let state = LAATodayCalendar()
        let started = expectation(description: "older request started")
        let oldRead = Task { @MainActor in
            await state.refresh(isPaired: true) {
                started.fulfill()
                try await Task.sleep(for: .milliseconds(80))
                return LAACalendarResponse(items: [])
            }
        }
        await fulfillment(of: [started], timeout: 1)
        await state.refresh(isPaired: false) { XCTFail("Unpaired state must not fetch"); return LAACalendarResponse(items: []) }
        await oldRead.value
        XCTAssertFalse(state.loaded)
        XCTAssertNotNil(state.errorMessage)
    }

    func testSwitchingToAllDayPreservesAnExclusiveNextDayEndAcrossDST() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 10))!
        let range = LAACalendarDates.allDayRange(start: start, end: start.addingTimeInterval(3600), calendar: calendar)
        XCTAssertEqual(calendar.component(.hour, from: range.start), 0)
        XCTAssertEqual(calendar.component(.day, from: range.end), 2)
        XCTAssertEqual(calendar.component(.hour, from: range.end), 0)
        XCTAssertEqual(range.duration, 25 * 3600)
    }

    func testCalendarModesUseLocalDayBoundariesAcrossDSTAndRespect42DayBridgeLimit() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12))!
        for mode in LAACalendarMode.allCases {
            let range = mode.range(containing: date, calendar: calendar)
            XCTAssertEqual(calendar.component(.hour, from: range.start), 0)
            XCTAssertEqual(calendar.component(.hour, from: range.end), 0)
            XCTAssertTrue(range.contains(date))
            let days = calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 0
            let expected = (mode == .month || mode == .year) ? 42 : mode == .day ? 1 : 7
            XCTAssertEqual(days, expected)

            let fetch = mode.fetchRange(containing: date, calendar: calendar)
            let fetchDays = calendar.dateComponents([.day], from: fetch.start, to: fetch.end).day ?? 0
            XCTAssertLessThanOrEqual(fetchDays, 42)
            XCTAssertTrue(fetch.contains(date))
        }
    }

    func testPhoneEventLinkCannotReopenDismissedSheetOrReplaceManualSelection() {
        let start = Date(timeIntervalSince1970: 1_797_000_000)
        let cached = LAACalendarEvent(id: "one:same", title: "Cached", start: start, end: start.addingTimeInterval(60),
                                      allDay: false, location: nil, googleID: "same", calendarId: "one")
        let other = LAACalendarEvent(id: "two:same", title: "Other", start: start, end: start.addingTimeInterval(60),
                                     allDay: false, location: nil, googleID: "same", calendarId: "two")
        var dismissed = LAAPhoneCalendarSelection.pending
        XCTAssertTrue(dismissed.beginLink(cached: cached))
        XCTAssertEqual(dismissed.event?.id, cached.id)
        dismissed.event = nil // SwiftUI writes nil through sheet(item:) on swipe-down.
        XCTAssertFalse(dismissed.finishLink(cached))
        XCTAssertNil(dismissed.event)
        XCTAssertFalse(dismissed.beginLink(cached: cached), "Reappearing must not replay the link")

        var manual = LAAPhoneCalendarSelection.pending
        XCTAssertTrue(manual.beginLink(cached: nil))
        manual.event = other
        XCTAssertFalse(manual.finishLink(cached))
        XCTAssertEqual(manual.event?.id, other.id)
        manual.event = nil
        XCTAssertFalse(manual.finishLink(nil), "A stale failure must not surface an error")
    }

    func testPhoneEventLinkRefreshesOnceAndPreservesCacheOnFailure() {
        let start = Date(timeIntervalSince1970: 1_797_000_000)
        let cached = LAACalendarEvent(id: "one:event", title: "Meeting", start: start, end: start.addingTimeInterval(60),
                                      allDay: false, location: nil)
        var fresh = cached
        fresh.notes = "Updated"
        for initial in [cached, nil] {
            var selection = LAAPhoneCalendarSelection.pending
            XCTAssertTrue(selection.beginLink(cached: initial))
            XCTAssertFalse(selection.beginLink(cached: nil))
            XCTAssertTrue(selection.finishLink(fresh))
            XCTAssertEqual(selection.event?.notes, "Updated")
            XCTAssertFalse(selection.finishLink(nil))
            XCTAssertFalse(selection.beginLink(cached: initial))
        }
        var failed = LAAPhoneCalendarSelection.pending
        XCTAssertTrue(failed.beginLink(cached: cached))
        XCTAssertTrue(failed.finishLink(nil))
        XCTAssertEqual(failed.event?.id, cached.id)
    }

    func testIdenticalEventIDsInDifferentCalendarsRemainDistinctAndKeepDetail() throws {
        let source = #"{"items":[{"id":"same","calendarId":"one+team@example.com","title":"Meeting","start":"2026-11-02T01:00:00Z","end":"2026-11-02T02:00:00Z","allDay":false,"description":"Notes","etag":"version","attendees":[{"email":"guest@example.com","name":"Guest","response":"accepted"}],"attachments":[{"title":"Brief","url":"https://example.com/brief"}],"recurrence":["RRULE:FREQ=WEEKLY"]},{"id":"same","calendarId":"two@example.com","title":"Other","start":"2026-11-02T01:00:00Z","end":"2026-11-02T02:00:00Z","allDay":false}]}"#
        let decoded = try JSONDecoder().decode(LAACalendarResponse.self, from: Data(source.utf8))
        let values = try decoded.items.map { try $0.value() }
        XCTAssertEqual(Set(values.map(\.id)).count, 2)
        let stored = try JSONDecoder().decode([LAACalendarEvent].self, from: JSONEncoder().encode(values))
        XCTAssertEqual(stored.first?.calendarId, "one+team@example.com")
        XCTAssertEqual(stored.first?.notes, "Notes")
        XCTAssertEqual(stored.first?.attendees?.first?.response, "accepted")
        XCTAssertEqual(stored.first?.attachments?.first?.title, "Brief")
        XCTAssertEqual(stored.first?.recurrence, ["RRULE:FREQ=WEEKLY"])
    }

    func testCalendarListFetchPolicySkipsRedundantCallsWithinTTLAndForcesOnReloadOrRevisionChange() {
        let fetchedAt = Date(timeIntervalSince1970: 1_797_000_000)

        XCTAssertTrue(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: false, fetchedAt: fetchedAt, fetchedRevision: 3,
            bridgeRevision: 3, force: false, now: fetchedAt.addingTimeInterval(5)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: true, fetchedAt: nil, fetchedRevision: 3,
            bridgeRevision: 3, force: false, now: fetchedAt
        ))
        XCTAssertFalse(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: true, fetchedAt: fetchedAt, fetchedRevision: 3,
            bridgeRevision: 3, force: false, now: fetchedAt
        ))
        XCTAssertFalse(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: true, fetchedAt: fetchedAt, fetchedRevision: 3,
            bridgeRevision: 3, force: false, now: fetchedAt.addingTimeInterval(59.5)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: true, fetchedAt: fetchedAt, fetchedRevision: 3,
            bridgeRevision: 3, force: false, now: fetchedAt.addingTimeInterval(60)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: true, fetchedAt: fetchedAt, fetchedRevision: 3,
            bridgeRevision: 3, force: false, now: fetchedAt.addingTimeInterval(-1)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: true, fetchedAt: fetchedAt, fetchedRevision: 3,
            bridgeRevision: 4, force: false, now: fetchedAt.addingTimeInterval(5)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchCalendars(
            hasCalendars: true, fetchedAt: fetchedAt, fetchedRevision: 3,
            bridgeRevision: 3, force: true, now: fetchedAt.addingTimeInterval(1)
        ))
    }

    func testEventsFetchPolicyAndRangeKeyEliminateRedundantSameWeekFetches() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        cal.firstWeekday = 1 // Sunday-first
        let tue = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10)))
        let thu = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15)))
        let nextTue = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 10)))

        // Sibling days inside the same week produce the exact same refresh key in Day mode.
        let keyTue = LAATodayRefreshKey.forState(
            active: true, section: .schedule, bridgeRevision: 1, mode: .day,
            selectedDate: tue, filterSelectionRevision: 0, dayBoundaryRevision: 0, calendar: cal
        )
        let keyThu = LAATodayRefreshKey.forState(
            active: true, section: .schedule, bridgeRevision: 1, mode: .day,
            selectedDate: thu, filterSelectionRevision: 0, dayBoundaryRevision: 0, calendar: cal
        )
        let keyNextWeek = LAATodayRefreshKey.forState(
            active: true, section: .schedule, bridgeRevision: 1, mode: .day,
            selectedDate: nextTue, filterSelectionRevision: 0, dayBoundaryRevision: 0, calendar: cal
        )
        XCTAssertEqual(keyTue, keyThu)
        XCTAssertNotEqual(keyTue, keyNextWeek)

        // Switching to Month mode expands the fetch range, producing a distinct key.
        let keyMonth = LAATodayRefreshKey.forState(
            active: true, section: .schedule, bridgeRevision: 1, mode: .month,
            selectedDate: tue, filterSelectionRevision: 0, dayBoundaryRevision: 0, calendar: cal
        )
        XCTAssertNotEqual(keyTue, keyMonth)

        // Same range key within TTL skips redundant fetch; forced or changed range refetches.
        let fetchedAt = Date(timeIntervalSince1970: 1_797_000_000)
        XCTAssertFalse(LAATodayCalendar.shouldFetchEvents(
            requestKey: "k1", lastRequestKey: "k1", loaded: true,
            fetchedAt: fetchedAt, fetchedRevision: 2, bridgeRevision: 2,
            force: false, now: fetchedAt.addingTimeInterval(29)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchEvents(
            requestKey: "k1", lastRequestKey: "k1", loaded: true,
            fetchedAt: fetchedAt, fetchedRevision: 2, bridgeRevision: 2,
            force: false, now: fetchedAt.addingTimeInterval(30)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchEvents(
            requestKey: "k2", lastRequestKey: "k1", loaded: true,
            fetchedAt: fetchedAt, fetchedRevision: 2, bridgeRevision: 2,
            force: false, now: fetchedAt.addingTimeInterval(2)
        ))
        XCTAssertTrue(LAATodayCalendar.shouldFetchEvents(
            requestKey: "k1", lastRequestKey: "k1", loaded: true,
            fetchedAt: fetchedAt, fetchedRevision: 2, bridgeRevision: 2,
            force: true, now: fetchedAt.addingTimeInterval(1)
        ))

        // Multi-day event marks every spanned day in Year overview heatmap.
        let multiStart = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0)))
        let multiEnd = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 0)))
        let multiEvent = LAACalendarEvent(id: "multi", title: "Retreat", start: multiStart, end: multiEnd, allDay: true, location: nil)
        let keys = LAATodayYearOverviewView.eventDayKeys(events: [multiEvent], year: 2026, calendar: cal)
        XCTAssertTrue(keys.contains("2026-12-15"))
        XCTAssertTrue(keys.contains("2026-12-16"))
        XCTAssertTrue(keys.contains("2026-12-17"))
        XCTAssertFalse(keys.contains("2026-12-18"))
    }

    func testYearOverviewEventDayKeysUsesSuppliedCalendarTimeZone() throws {
        var tokyoCal = Calendar(identifier: .gregorian)
        tokyoCal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        // Single-day event at JST date boundary (00:00-01:00 JST == previous day 15:00-16:00 UTC).
        let boundaryStart = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0, minute: 0)))
        let boundaryEnd = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 1, minute: 0)))
        let boundaryEvent = LAACalendarEvent(
            id: "jst-midnight", title: "Midnight Check", start: boundaryStart, end: boundaryEnd, allDay: false, location: nil
        )
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [boundaryEvent], year: 2026, calendar: tokyoCal), ["2026-12-15"])
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [boundaryEvent], year: 2026, calendar: utcCal), ["2026-12-14"])

        // Multi-day event spanning midnight and month boundary (2026-11-30 23:00 - 2026-12-02 01:00 JST).
        let monthSpanStart = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 0)))
        let monthSpanEnd = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 1, minute: 0)))
        let monthSpanEvent = LAACalendarEvent(
            id: "month-span", title: "Month End", start: monthSpanStart, end: monthSpanEnd, allDay: false, location: nil
        )
        XCTAssertEqual(
            LAATodayYearOverviewView.eventDayKeys(events: [monthSpanEvent], year: 2026, calendar: tokyoCal),
            ["2026-11-30", "2026-12-01", "2026-12-02"]
        )
        XCTAssertEqual(
            LAATodayYearOverviewView.eventDayKeys(events: [monthSpanEvent], year: 2026, calendar: utcCal),
            ["2026-11-30", "2026-12-01"]
        )

        // Year-boundary event (2026-12-31 23:00 - 2027-01-01 01:00 JST == 2026-12-31 14:00 - 16:00 UTC).
        let yearSpanStart = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 0)))
        let yearSpanEnd = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 1, minute: 0)))
        let yearSpanEvent = LAACalendarEvent(
            id: "year-span", title: "New Year", start: yearSpanStart, end: yearSpanEnd, allDay: false, location: nil
        )
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [yearSpanEvent], year: 2026, calendar: tokyoCal), ["2026-12-31"])
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [yearSpanEvent], year: 2027, calendar: tokyoCal), ["2027-01-01"])
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [yearSpanEvent], year: 2026, calendar: utcCal), ["2026-12-31"])
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [yearSpanEvent], year: 2027, calendar: utcCal), [])

        // All-day Dec 31 event ending strictly at Jan 1 00:00 JST does not leak into 2027.
        let nyeStart = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 0)))
        let nyeEnd = try XCTUnwrap(tokyoCal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0)))
        let nyeEvent = LAACalendarEvent(id: "nye", title: "NYE", start: nyeStart, end: nyeEnd, allDay: true, location: nil)
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [nyeEvent], year: 2026, calendar: tokyoCal), ["2026-12-31"])
        XCTAssertEqual(LAATodayYearOverviewView.eventDayKeys(events: [nyeEvent], year: 2027, calendar: tokyoCal), [])
    }

    @MainActor func testToggleCalendarSelectionBumpsFilterRevisionWithoutProgrammaticChurn() {
        let calA = LAAGoogleCalendar(id: "work@example.com", title: "Work", color: "#00585E", selected: true, writable: true)
        let calB = LAAGoogleCalendar(id: "personal@example.com", title: "Personal", color: "#2E6B4A", selected: true, writable: true)
        let model = LAATodayCalendar(eventsForTesting: [], calendarsForTesting: [calA, calB])

        XCTAssertEqual(model.filterSelectionRevision, 0)
        // Programmatic hydration updates selectedCalendarIDs without bumping filterSelectionRevision.
        model.selectedCalendarIDs = [calA.id]
        XCTAssertEqual(model.filterSelectionRevision, 0)

        model.toggleCalendarSelection(calB.id)
        XCTAssertEqual(model.selectedCalendarIDs, [calA.id, calB.id])
        XCTAssertEqual(model.filterSelectionRevision, 1)

        model.toggleCalendarSelection(calA.id)
        XCTAssertEqual(model.selectedCalendarIDs, [calB.id])
        XCTAssertEqual(model.filterSelectionRevision, 2)
    }

    func testPlanRefreshKeyAndSubTabEdgeSwipeGateOnIPhoneTabActiveAndVisibility() {
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true))
        XCTAssertFalse(LAAAppActivityState.shouldPoll(scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: true))
        XCTAssertTrue(LAAAppActivityState.shouldPoll(scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true))

        let base = LAATodayRefreshKey(
            active: false, section: .schedule, bridgeRevision: 1, mode: .day,
            dayStartSeconds: 1_797_000_000, filterSelectionRevision: 0, dayBoundaryRevision: 0
        )
        let active = LAATodayRefreshKey(
            active: true, section: .schedule, bridgeRevision: 1, mode: .day,
            dayStartSeconds: 1_797_000_000, filterSelectionRevision: 0, dayBoundaryRevision: 0
        )
        let filtered = LAATodayRefreshKey(
            active: true, section: .schedule, bridgeRevision: 1, mode: .day,
            dayStartSeconds: 1_797_000_000, filterSelectionRevision: 1, dayBoundaryRevision: 0
        )
        let nextDay = LAATodayRefreshKey(
            active: true, section: .schedule, bridgeRevision: 1, mode: .day,
            dayStartSeconds: 1_797_000_000, filterSelectionRevision: 1, dayBoundaryRevision: 1
        )
        XCTAssertNotEqual(base, active)
        XCTAssertNotEqual(active, filtered)
        XCTAssertNotEqual(filtered, nextDay)

        XCTAssertTrue(LAATodayView.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            showPairing: false, showNewEvent: false, hasSelectedEvent: false
        ))
        XCTAssertFalse(LAATodayView.allowsSubTabEdgeSwipe(
            tabActive: false, desktop: false, behindSettingsCard: false,
            showPairing: false, showNewEvent: false, hasSelectedEvent: false
        ))
        XCTAssertFalse(LAATodayView.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: true, behindSettingsCard: false,
            showPairing: false, showNewEvent: false, hasSelectedEvent: false
        ))
        XCTAssertFalse(LAATodayView.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: true,
            showPairing: false, showNewEvent: false, hasSelectedEvent: false
        ))
        XCTAssertFalse(LAATodayView.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            showPairing: true, showNewEvent: false, hasSelectedEvent: false
        ))
        XCTAssertFalse(LAATodayView.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            showPairing: false, showNewEvent: true, hasSelectedEvent: false
        ))
        XCTAssertFalse(LAATodayView.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            showPairing: false, showNewEvent: false, hasSelectedEvent: true
        ))
    }

    func testPlanDayAndRoutineTimelinesStopTickingWhenIPhoneTabIsInactive() {
        // Schedule Day timeline: iPhone requires active scene AND active Plan tab.
        XCTAssertTrue(LAATodayDayTimelineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false
        ))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(
            scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(
            scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true
        ))
        // Schedule Day timeline: Mac stays live unfocused-visible when active, stops off-screen or inactive tab.
        XCTAssertTrue(LAATodayDayTimelineView.shouldTickTimeline(
            scenePhase: .inactive, isOnScreen: true, desktop: true, tabActive: true
        ))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: false, desktop: true, tabActive: true
        ))
        XCTAssertFalse(LAATodayDayTimelineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: true, desktop: true, tabActive: false
        ))

        // Routine timeline: iPhone requires active scene AND active Plan tab.
        XCTAssertTrue(LAATodayRoutineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false
        ))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(
            scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(
            scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true
        ))
        // Routine timeline: Mac stays live unfocused-visible when active, stops off-screen or inactive tab.
        XCTAssertTrue(LAATodayRoutineView.shouldTickTimeline(
            scenePhase: .inactive, isOnScreen: true, desktop: true, tabActive: true
        ))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: false, desktop: true, tabActive: true
        ))
        XCTAssertFalse(LAATodayRoutineView.shouldTickTimeline(
            scenePhase: .active, isOnScreen: true, desktop: true, tabActive: false
        ))
    }

    func testDayTimelineFocusHeaderStateCountsDownAcrossMinuteTicksAndTransitionsToActive() throws {
        let base = Date(timeIntervalSince1970: 1_766_200_000)
        let focus = LAACalendarEvent(
            id: "focus",
            title: "Design Review",
            start: base.addingTimeInterval(10 * 60),
            end: base.addingTimeInterval(40 * 60),
            allDay: false,
            location: nil
        )
        let allDay = LAACalendarEvent(
            id: "allday",
            title: "展示会",
            start: base,
            end: base.addingTimeInterval(24 * 3600),
            allDay: true,
            location: nil
        )
        let events = [allDay, focus]

        // 10 minutes before start: upcoming with 10m remaining.
        let before = try XCTUnwrap(LAATodayDayTimelineView.focusHeaderState(events: events, at: base))
        XCTAssertEqual(before.entry.id, "focus")
        XCTAssertFalse(before.isNow)
        XCTAssertEqual(before.remainingMinutes, 10)

        // 60s ticks count down while upcoming.
        let tick1 = try XCTUnwrap(LAATodayDayTimelineView.focusHeaderState(events: events, at: base.addingTimeInterval(60)))
        XCTAssertFalse(tick1.isNow)
        XCTAssertEqual(tick1.remainingMinutes, 9)
        let tick2 = try XCTUnwrap(LAATodayDayTimelineView.focusHeaderState(events: events, at: base.addingTimeInterval(120)))
        XCTAssertFalse(tick2.isNow)
        XCTAssertEqual(tick2.remainingMinutes, 8)

        // At start: transitions to active with 30m remaining.
        let atStart = try XCTUnwrap(LAATodayDayTimelineView.focusHeaderState(events: events, at: base.addingTimeInterval(10 * 60)))
        XCTAssertTrue(atStart.isNow)
        XCTAssertEqual(atStart.remainingMinutes, 30)

        // 60s tick while active counts down to 29m.
        let activeTick = try XCTUnwrap(LAATodayDayTimelineView.focusHeaderState(events: events, at: base.addingTimeInterval(11 * 60)))
        XCTAssertTrue(activeTick.isNow)
        XCTAssertEqual(activeTick.remainingMinutes, 29)

        // After end: no focus candidate.
        XCTAssertNil(LAATodayDayTimelineView.focusHeaderState(events: events, at: base.addingTimeInterval(40 * 60)))
    }

    func testTodayMonthVoiceOverDateCountsOverflowAndSkippedNoticesFollowAppLanguage() throws {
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

        XCTAssertEqual(LAATodayMonthAccessibility.weekdaySymbols(language: .localization("ja")), ["日", "月", "火", "水", "木", "金", "土"])
        XCTAssertEqual(LAATodayMonthAccessibility.weekdaySymbols(language: .localization("en")), ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"])
        XCTAssertEqual(LAATodayPaymentsAccessibility.weekdaySymbols(language: .localization("ja")), ["月", "火", "水", "木", "金", "土", "日"])
        XCTAssertEqual(LAATodayPaymentsAccessibility.weekdaySymbols(language: .localization("en")), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .month, selectedDate: day, weekDays: [], language: .localization("ja"), timeZone: tokyo), "2026年12月")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .month, selectedDate: day, weekDays: [], language: .localization("en"), timeZone: tokyo), "Dec 2026")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .year, selectedDate: day, weekDays: [], language: .localization("ja"), timeZone: tokyo), "2026年")
        XCTAssertEqual(LAATodayMonthAccessibility.headerPrimaryTitle(mode: .year, selectedDate: day, weekDays: [], language: .localization("en"), timeZone: tokyo), "2026")
        XCTAssertEqual(LAATodayMonthAccessibility.monthTitle(month: 12, language: .localization("ja"), style: .abbreviated), "12月")
        XCTAssertEqual(LAATodayMonthAccessibility.monthTitle(month: 12, language: .localization("en"), style: .abbreviated), "Dec")
        XCTAssertEqual(LAATodayMonthAccessibility.yearMonthTitle(year: 2026, month: 12, language: .localization("ja")), "2026年12月")
        XCTAssertEqual(LAATodayMonthAccessibility.yearMonthTitle(year: 2026, month: 12, language: .localization("en")), "December 2026")
        XCTAssertEqual(LAATodayPaymentsAccessibility.periodTitle(year: 2026, month: 12, showAnnual: false, language: .localization("ja")), "12月")
        XCTAssertEqual(LAATodayPaymentsAccessibility.periodTitle(year: 2026, month: 12, showAnnual: false, language: .localization("en")), "December")
        XCTAssertEqual(LAATodayPaymentsEngine.weekdayLabel(year: 2026, month: 12, day: 21, language: .localization("ja")), "月曜")
        XCTAssertEqual(LAATodayPaymentsEngine.weekdayLabel(year: 2026, month: 12, day: 21, language: .localization("en")), "Mon")

        for language in AppLanguage.selectable where language != .system {
            let dayText = LAATodayMonthAccessibility.dayLabel(day, eventCount: 2, language: language, timeZone: tokyo)
            let plusText = LAATodayMonthAccessibility.overflowLabel(shown: 1, overflow: 2, language: language)
            let noticeText = LAATodayMonthAccessibility.skippedEventsNotice(count: 2, language: language)
            let monthText = LAATodayMonthAccessibility.yearMonthTitle(day, language: language, timeZone: tokyo)
            let yearText = LAATodayMonthAccessibility.yearTitle(2026, language: language)
            let sundayWeek = LAATodayMonthAccessibility.weekdaySymbols(language: language)
            let mondayWeek = LAATodayPaymentsAccessibility.weekdaySymbols(language: language)
            XCTAssertEqual(sundayWeek.count, 7)
            XCTAssertEqual(mondayWeek.count, 7)
            XCTAssertEqual(mondayWeek.first, sundayWeek[1])
            XCTAssertEqual(mondayWeek.last, sundayWeek[0])
            for value in [dayText, plusText, noticeText, monthText, yearText] + sundayWeek + mondayWeek {
                XCTAssertFalse(value.isEmpty, "Empty localization for \(language.rawValue)")
                XCTAssertFalse(value.contains("%lld"), "Unformatted placeholder in \(language.rawValue): \(value)")
                XCTAssertFalse(value.contains("%@"), "Unformatted placeholder in \(language.rawValue): \(value)")
            }
        }
    }

    func testCalendarDetailCopyAndWhenTextFollowAppLanguage() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let ja = AppLanguage.localization("ja")
        let en = AppLanguage.localization("en")
        let japanesePattern = "\\p{sc=Han}|\\p{sc=Hiragana}|\\p{sc=Katakana}"

        func hasJapanese(_ value: String) -> Bool {
            value.range(of: japanesePattern, options: .regularExpression) != nil
        }

        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ timeZone: TimeZone) -> Date {
            var comps = DateComponents()
            comps.calendar = Calendar(identifier: .gregorian)
            comps.timeZone = timeZone
            comps.year = year
            comps.month = month
            comps.day = day
            comps.hour = hour
            comps.minute = minute
            return comps.date!
        }

        // Copy follows the app language; JA stays byte-for-byte identical.
        XCTAssertEqual(LAACalendarDetailCopy.recurringNote(language: ja), "この回だけを変更します")
        XCTAssertEqual(LAACalendarDetailCopy.deleteTitle(isRecurring: true, language: ja), "繰り返し全体を削除しますか？")
        XCTAssertEqual(LAACalendarDetailCopy.deleteTitle(isRecurring: false, language: ja), "この予定を削除しますか？")
        XCTAssertEqual(LAACalendarDetailCopy.deleteMessage(language: ja), "参加者にはGoogleから取消通知が届きます。")

        let englishCopy: [(String, String)] = [
            (LAACalendarDetailCopy.recurringNote(language: en), "Only this occurrence will be changed."),
            (LAACalendarDetailCopy.deleteTitle(isRecurring: true, language: en), "Delete the entire recurring series?"),
            (LAACalendarDetailCopy.deleteTitle(isRecurring: false, language: en), "Delete this event?"),
            (LAACalendarDetailCopy.deleteMessage(language: en), "Google will send a cancellation notice to attendees."),
        ]
        for (actual, expected) in englishCopy {
            XCTAssertEqual(actual, expected)
            XCTAssertFalse(hasJapanese(actual), "Japanese characters leaked into English calendar copy: \(actual)")
        }

        // All-day event: both days are named.
        let allDayStart = date(2026, 12, 21, 0, 0, tokyo)
        let allDayEnd = date(2026, 12, 22, 0, 0, tokyo)
        XCTAssertEqual(
            LAACalendarDetailCopy.whenText(start: allDayStart, end: allDayEnd, allDay: true, language: ja, timeZone: tokyo),
            "12月21日（月） – 12月22日（火）"
        )
        XCTAssertEqual(
            LAACalendarDetailCopy.whenText(start: allDayStart, end: allDayEnd, allDay: true, language: en, timeZone: tokyo),
            "Mon, Dec 21 – Tue, Dec 22"
        )

        // Timed event ending on its start day names the day once.
        let sameDayStart = date(2026, 12, 21, 10, 0, tokyo)
        let sameDayEnd = date(2026, 12, 21, 11, 30, tokyo)
        XCTAssertEqual(
            LAACalendarDetailCopy.whenText(start: sameDayStart, end: sameDayEnd, allDay: false, language: ja, timeZone: tokyo),
            "12月21日（月） 10:00 – 11:30"
        )
        let enSameDay = LAACalendarDetailCopy.whenText(start: sameDayStart, end: sameDayEnd, allDay: false, language: en, timeZone: tokyo)
            .replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(enSameDay, "Mon, Dec 21, 10:00 AM – 11:30 AM")
        XCTAssertFalse(hasJapanese(enSameDay))

        // Timed event crossing midnight names both days and both times.
        let crossStart = date(2026, 12, 21, 23, 0, tokyo)
        let crossEnd = date(2026, 12, 22, 1, 0, tokyo)
        XCTAssertEqual(
            LAACalendarDetailCopy.whenText(start: crossStart, end: crossEnd, allDay: false, language: ja, timeZone: tokyo),
            "12月21日（月） 23:00 – 12月22日（火） 1:00"
        )
        let enCross = LAACalendarDetailCopy.whenText(start: crossStart, end: crossEnd, allDay: false, language: en, timeZone: tokyo)
            .replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(enCross, "Mon, Dec 21, 11:00 PM – Tue, Dec 22, 1:00 AM")
        XCTAssertFalse(hasJapanese(enCross))

        // JST/UTC boundary: 2026-12-14T16:00:00Z is Dec 15 01:00 JST and Dec 14 16:00 UTC.
        let boundary = Date(timeIntervalSince1970: 1_797_264_000)
        let boundaryEnd = boundary.addingTimeInterval(3600)
        XCTAssertEqual(
            LAACalendarDetailCopy.whenText(start: boundary, end: boundaryEnd, allDay: false, language: ja, timeZone: tokyo),
            "12月15日（火） 1:00 – 2:00"
        )
        XCTAssertEqual(
            LAACalendarDetailCopy.whenText(start: boundary, end: boundaryEnd, allDay: false, language: ja, timeZone: utc),
            "12月14日（月） 16:00 – 17:00"
        )
        let enTokyo = LAACalendarDetailCopy.whenText(start: boundary, end: boundaryEnd, allDay: false, language: en, timeZone: tokyo)
            .replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(enTokyo, "Tue, Dec 15, 1:00 AM – 2:00 AM")
        let enUTC = LAACalendarDetailCopy.whenText(start: boundary, end: boundaryEnd, allDay: false, language: en, timeZone: utc)
            .replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(enUTC, "Mon, Dec 14, 4:00 PM – 5:00 PM")
        for value in [enTokyo, enUTC] {
            XCTAssertFalse(hasJapanese(value), "Japanese characters leaked into English whenText: \(value)")
            XCTAssertFalse(value.contains("年") || value.contains("月") || value.contains("日") || value.contains("曜"), "Japanese date pattern in English whenText: \(value)")
        }
    }

    @MainActor func testCalendarErrorMessagesUnpairedAndEmptyCopyFollowAppLanguage() async {
        let ja = AppLanguage.localization("ja")
        let en = AppLanguage.localization("en")
        let japanesePattern = "\\p{sc=Han}|\\p{sc=Hiragana}|\\p{sc=Katakana}"

        func hasJapanese(_ value: String) -> Bool {
            value.range(of: japanesePattern, options: .regularExpression) != nil
        }

        // All 8 LAABridgeHTTPError codes.
        let codeCases: [(code: String, ja: String, en: String)] = [
            ("calendar_not_configured", "Googleカレンダーは未連携です", "Google Calendar is not connected."),
            ("calendar_auth_required", "Googleカレンダーの再認証が必要です", "Google Calendar needs to be re-authenticated."),
            ("calendar_access_denied", "カレンダーの読み取り権限がありません", "No permission to read this calendar."),
            ("calendar_unavailable", "Googleカレンダーに接続できません", "Can't connect to Google Calendar."),
            ("calendar_not_found", "予定が見つかりません", "Event not found."),
            ("calendar_conflict", "予定が別の場所で変更されました", "This event was changed elsewhere."),
            ("calendar_too_many_events", "予定が多すぎます。表示するカレンダーを減らしてください。", "Too many events. Reduce the number of visible calendars."),
            ("calendar_invalid_response", "カレンダーの応答を読み取れません", "Couldn't read the calendar response."),
        ]
        var jaMessages: [String] = []
        var enMessages: [String] = []
        for item in codeCases {
            let err = LAABridgeHTTPError(
                status: 503,
                code: item.code,
                message: "secret upstream detail",
                retryable: false,
                details: nil,
                requestId: nil,
                currentETag: nil
            )
            let actualJA = LAATodayCalendar.message(for: err, language: ja)
            let actualEN = LAATodayCalendar.message(for: err, language: en)
            XCTAssertEqual(actualJA, item.ja, "JA mismatch for \(item.code)")
            XCTAssertEqual(actualEN, item.en, "EN mismatch for \(item.code)")
            XCTAssertFalse(hasJapanese(actualEN), "Japanese leaked into EN for \(item.code): \(actualEN)")
            XCTAssertFalse(actualJA.contains("secret") || actualEN.contains("secret"))
            jaMessages.append(actualJA)
            enMessages.append(actualEN)
        }
        XCTAssertEqual(Set(jaMessages).count, codeCases.count)
        XCTAssertEqual(Set(enMessages).count, codeCases.count)

        // HTTP status fallbacks (401 / 403 / 404).
        let statusCases: [(status: Int, ja: String, en: String)] = [
            (401, "Macへの再接続が必要です", "Please reconnect to your Mac."),
            (403, "この端末にはカレンダーの権限がありません", "This device doesn't have permission for Calendar."),
            (404, "Macのカレンダー連携の更新が必要です", "Update the calendar integration on your Mac."),
        ]
        for item in statusCases {
            let err = LAABridgeHTTPError(
                status: item.status,
                code: "unknown_calendar_error",
                message: "secret status detail",
                retryable: false,
                details: nil,
                requestId: nil,
                currentETag: nil
            )
            let actualJA = LAATodayCalendar.message(for: err, language: ja)
            let actualEN = LAATodayCalendar.message(for: err, language: en)
            XCTAssertEqual(actualJA, item.ja, "JA mismatch for HTTP \(item.status)")
            XCTAssertEqual(actualEN, item.en, "EN mismatch for HTTP \(item.status)")
            XCTAssertFalse(hasJapanese(actualEN), "Japanese leaked into EN for HTTP \(item.status): \(actualEN)")
            XCTAssertFalse(actualJA.contains("secret") || actualEN.contains("secret"))
        }

        // LAABridgeError unauthorized / revoked.
        for bridgeError in [LAABridgeError.unauthorized, LAABridgeError.revoked] {
            let actualJA = LAATodayCalendar.message(for: bridgeError, language: ja)
            let actualEN = LAATodayCalendar.message(for: bridgeError, language: en)
            XCTAssertEqual(actualJA, "Macへの再接続が必要です")
            XCTAssertEqual(actualEN, "Please reconnect to your Mac.")
            XCTAssertFalse(hasJapanese(actualEN))
        }

        // Default fallbacks (URLError and unknown HTTP 500).
        let unknownHTTP = LAABridgeHTTPError(
            status: 500,
            code: "something_else",
            message: "secret 500",
            retryable: true,
            details: nil,
            requestId: nil,
            currentETag: nil
        )
        for fallbackError in [URLError(.notConnectedToInternet) as Error, unknownHTTP as Error] {
            let actualJA = LAATodayCalendar.message(for: fallbackError, language: ja)
            let actualEN = LAATodayCalendar.message(for: fallbackError, language: en)
            XCTAssertEqual(actualJA, "予定を読み取れませんでした。再試行してください。")
            XCTAssertEqual(actualEN, "Couldn't load events. Please try again.")
            XCTAssertFalse(hasJapanese(actualEN))
            XCTAssertFalse(actualEN.contains("secret"))
        }

        // Unpaired guidance and empty schedule / detail states.
        let copyPairs: [(String, String, String, String)] = [
            (LAATodayCalendarCopy.connectMessage(language: ja), "Macと未接続です",
             LAATodayCalendarCopy.connectMessage(language: en), "Disconnected"),
            (LAATodayCalendarCopy.unpairedPromptDetail(language: ja), "設定からMacに接続してください",
             LAATodayCalendarCopy.unpairedPromptDetail(language: en), "Connect to your Mac from Settings."),
            (LAATodayCalendarCopy.connectAction(language: ja), "Macに接続",
             LAATodayCalendarCopy.connectAction(language: en), "Connect to Mac"),
            (LAATodayCalendarCopy.retryAction(language: ja), "再試行",
             LAATodayCalendarCopy.retryAction(language: en), "Retry"),
            (LAATodayCalendarCopy.noEvents(language: ja), "予定はありません",
             LAATodayCalendarCopy.noEvents(language: en), "No Events"),
            (LAATodayCalendarCopy.noEventSelected(language: ja), "予定を選んでください。",
             LAATodayCalendarCopy.noEventSelected(language: en), "Select an event."),
        ]
        for (actualJA, expectedJA, actualEN, expectedEN) in copyPairs {
            XCTAssertEqual(actualJA, expectedJA)
            XCTAssertEqual(actualEN, expectedEN)
            XCTAssertFalse(hasJapanese(actualEN), "Japanese leaked into EN copy: \(actualEN)")
        }

        XCTAssertEqual(LAATodayDesktopView.emptyEventDetail(language: ja).title, "予定を選んでください。")
        XCTAssertEqual(LAATodayDesktopView.emptyEventDetail(language: en).title, "Select an event.")

        // Dynamic displayErrorMessage(language:) follows language switches without re-fetching.
        let state = LAATodayCalendar()
        XCTAssertFalse(state.canReportEmpty)
        await state.refresh(isPaired: false) { LAACalendarResponse(items: []) }
        XCTAssertEqual(state.displayErrorMessage(language: ja), "Macと未接続です")
        XCTAssertEqual(state.displayErrorMessage(language: en), "Disconnected")
        XCTAssertFalse(state.canReportEmpty)

        let notConfigured = LAABridgeHTTPError(
            status: 503,
            code: "calendar_not_configured",
            message: "detail",
            retryable: false,
            details: nil,
            requestId: nil,
            currentETag: nil
        )
        await state.refresh(isPaired: true) { throw notConfigured }
        XCTAssertEqual(state.displayErrorMessage(language: ja), "Googleカレンダーは未連携です")
        XCTAssertEqual(state.displayErrorMessage(language: en), "Google Calendar is not connected.")

        XCTAssertFalse(state.canReportEmpty)
        await state.refresh(isPaired: true) { LAACalendarResponse(items: []) }
        XCTAssertTrue(state.canReportEmpty)
        XCTAssertNil(state.displayErrorMessage(language: ja))
        XCTAssertNil(state.displayErrorMessage(language: en))
        await state.refresh(isPaired: true) { throw notConfigured }
        XCTAssertTrue(state.loaded)
        XCTAssertFalse(state.canReportEmpty, "A stale empty cache cannot confirm an empty schedule after an error")

        // Explicit test error strings stay intact.
        let manual = LAATodayCalendar(errorForTesting: "Custom test error")
        XCTAssertEqual(manual.displayErrorMessage(language: ja), "Custom test error")
        XCTAssertEqual(manual.displayErrorMessage(language: en), "Custom test error")

        // All selectable non-system languages produce non-empty, placeholder-free copy.
        for language in AppLanguage.selectable where language != .system {
            let values = [
                LAATodayCalendarCopy.connectMessage(language: language),
                LAATodayCalendarCopy.unpairedPromptDetail(language: language),
                LAATodayCalendarCopy.noEvents(language: language),
                LAATodayCalendarCopy.noEventSelected(language: language),
                LAATodayCalendar.message(for: notConfigured, language: language),
                LAATodayCalendar.message(for: LAABridgeError.unauthorized, language: language),
                LAATodayCalendar.message(for: URLError(.timedOut), language: language),
            ]
            for value in values {
                XCTAssertFalse(value.isEmpty)
                XCTAssertFalse(value.contains("%@"))
                XCTAssertFalse(value.contains("%lld"))
            }
        }
    }

    @MainActor func testTodayENAndJAAbnormalAndRegressionSnapshots() async throws {
        let previousLanguage = AppLanguageStore.shared.selection
        defer { AppLanguageStore.shared.select(previousLanguage) }

        let today = Calendar.current.startOfDay(for: Date())
        var sample = LAACalendarEvent(
            id: "meeting",
            title: "Design Sync",
            start: today.addingTimeInterval(10 * 3600),
            end: today.addingTimeInterval(11 * 3600),
            allDay: false,
            location: "Studio"
        )
        sample.googleID = "meeting"
        sample.calendarId = "work@example.com"
        sample.etag = "version"
        sample.notes = "Agenda notes"
        sample.recurringEventId = "series-1"
        sample.recurrence = ["RRULE:FREQ=WEEKLY"]
        let calendars = [LAAGoogleCalendar(id: "work@example.com", title: "Work", color: "#00585E", selected: true, writable: true)]

        let errorCalendar = LAATodayCalendar(eventsForTesting: [], calendarsForTesting: calendars)
        await errorCalendar.refresh(isPaired: true) {
            throw LAABridgeHTTPError(
                status: 503,
                code: "calendar_not_configured",
                message: "not configured",
                retryable: false,
                details: nil,
                requestId: nil,
                currentETag: nil
            )
        }

        let unpairedCalendar = LAATodayCalendar()
        await unpairedCalendar.refresh(isPaired: false) { LAACalendarResponse(items: []) }

        let emptyCalendar = LAATodayCalendar(calendarsForTesting: calendars)
        await emptyCalendar.refresh(isPaired: true) { LAACalendarResponse(items: []) }

        var failures: [(String, LAATodayCalendar)] = []
        for status in [401, 403, 404, 500] {
            let model = LAATodayCalendar(calendarsForTesting: calendars)
            await model.refresh(isPaired: true) {
                throw LAABridgeHTTPError(status: status, code: nil, message: nil, retryable: nil,
                                         details: nil, requestId: nil, currentETag: nil)
            }
            failures.append(("schedule-http-\(status)", model))
        }
        let reload = LAATodayCalendar(calendarsForTesting: calendars)
        await reload.refresh(isPaired: true) { LAACalendarResponse(items: []) }
        XCTAssertTrue(reload.canReportEmpty)
        await reload.refresh(isPaired: true) { throw URLError(.timedOut) }
        failures.append(("schedule-reload-failed", reload))

        let paymentsStore = LAATodayPaymentsStore()
        paymentsStore.setForTesting(items: [], selectedDay: 21)
        let detailStore = LAATodayPaymentsStore()
        detailStore.setForTesting(items: [LAARecurringPayment(
            id: "fixture", source: .personal, editable: true, name: "Studio", plan: "Basic",
            category: "other", iconKey: "creditcard", amount: 1000, currency: "JPY",
            billingYen: 1000, monthlyYen: 1000, cadence: "monthly", billingDay: 21,
            billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []
        )], year: 2026, month: 12, selectedDay: 21)

        let goalsStore = LAATodayGoalsStore()
        goalsStore.setForTesting(
            LAATodayGoalsPayload(
                revision: "rev-i18n",
                profitTarget: .init(month: "2026-12", targetYen: 300_000, realizedYen: 128_400, realizedState: "provisional"),
                goals: [
                    LAATodayGoal(
                        id: "g-1",
                        title: "Ship Hortensia",
                        successCriteria: "Release EN/JA Today localization",
                        targetDate: "2027-01-31",
                        status: .adopted,
                        horizon: .short,
                        horizonSource: "explicit",
                        overdue: false,
                        progress: .init(done: 1, total: 2),
                        milestones: [
                            .init(id: "m-1", title: "Localize copy", targetDate: "2026-12-21", done: true, overdue: false),
                            .init(id: "m-2", title: "Verify release", targetDate: "2026-12-22", done: false, overdue: false),
                        ]
                    ),
                ],
                capabilities: .init(writable: true, reason: nil)
            ),
            phase: .loaded
        )

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let insets = previous?.safeAreaInsets ?? .zero
        let outDir = ProcessInfo.processInfo.environment["LAA_SNAPSHOT_OUT_DIR"]

        for (langCode, localeID) in [("en", "en_US"), ("ja", "ja_JP")] {
            let language = AppLanguage.localization(langCode)
            AppLanguageStore.shared.select(language)
            XCTAssertEqual(AppLanguage.current, language)
            XCTAssertEqual(errorCalendar.errorMessage, langCode == "ja" ? "Googleカレンダーは未連携です" : "Google Calendar is not connected.")
            XCTAssertEqual(unpairedCalendar.errorMessage, langCode == "ja" ? "Macと未接続です" : "Disconnected")
            XCTAssertTrue(emptyCalendar.canReportEmpty)
            let glassTabs = LAATab.destinations.map { LAAGlassTab($0, title: $0.title, icon: $0.icon) }
            var views: [(String, Bool, LAABridgeSession.Status, AnyView)] = [
                ("schedule-error", true, .paired, AnyView(LAATodayView(snapshot: errorCalendar, section: .schedule))),
                ("schedule-unpaired", true, .unpaired, AnyView(LAATodayView(snapshot: unpairedCalendar, section: .schedule))),
                ("schedule-empty", true, .paired, AnyView(LAATodayView(snapshot: emptyCalendar, section: .schedule))),
                ("empty-detail", false, .paired, AnyView(LAATodayDesktopView.emptyEventDetail(language: language))),
                ("calendar-detail", false, .paired, AnyView(LAACalendarDetail(event: sample, calendars: calendars, changed: {}))),
                ("payments", true, .paired, AnyView(LAATodayView(snapshot: emptyCalendar, section: .payments, paymentsSnapshot: paymentsStore))),
                ("goals", false, .paired, AnyView(LAATodayGoalsView(store: goalsStore, createID: 0, onCreateConsumed: {}, onConnect: {}))),
                ("desktop-payment", false, .paired, AnyView(LAATodayPaymentsView(store: detailStore, createID: 0, onCreateConsumed: {}, onConnect: {}))),
                ("desktop-goal", false, .paired, AnyView(LAATodayGoalsView(store: goalsStore, createID: 0, onCreateConsumed: {}, onConnect: {}))),
            ]
            for (name, model) in failures {
                XCTAssertNotNil(model.displayErrorMessage(language: language))
                XCTAssertFalse(model.canReportEmpty)
                views.append((name, true, .paired, AnyView(LAATodayView(snapshot: model, section: .schedule))))
            }
            for (name, showsTabBar, status, view) in views {
                let desktop = name.hasPrefix("desktop-")
                let size = CGSize(width: desktop ? 1280 : 440, height: 956)
                let scale: CGFloat = desktop ? 2 : 3
                let root: AnyView
                if showsTabBar {
                    root = AnyView(
                        NavigationStack { view }
                            .environment(\.laaTabBarVisible, true)
                            .laaGlassTabBar(glassTabs, selection: .constant(.today), isExpanded: .constant(false),
                                            isHidden: false, app: .owner(version: "")) {
                                EmptyView()
                            }
                    )
                } else {
                    // Standalone panes normally inherit the Plan container's background.
                    root = AnyView(NavigationStack {
                        view.frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(LAAColor.background.ignoresSafeArea())
                    })
                }
                let host = UIHostingController(rootView: root
                    .environmentObject(LAABridgeSession(statusForTesting: status))
                    .environment(\.laaDesktop, desktop)
                    .environment(\.locale, Locale(identifier: localeID))
                    .environment(\.laaPalette, LAAPalette(theme: LAAThemeSets.set(id: nil), dark: false, increasedContrast: false))
                    .preferredColorScheme(.light))
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: size.width + insets.left + insets.right, height: size.height)
                window.traitOverrides.horizontalSizeClass = desktop ? .regular : .compact
                window.traitOverrides.userInterfaceStyle = .light
                window.rootViewController = host
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
                try await Task.sleep(for: .milliseconds(300))
                host.view.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = true
                let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                let crop = CGRect(x: host.view.safeAreaInsets.left * scale, y: 0, width: size.width * scale, height: size.height * scale)
                let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop))
                let image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
                XCTAssertEqual(image.size, size)
                if let outDir, !outDir.isEmpty, let png = image.pngData() {
                    let url = URL(fileURLWithPath: outDir).appendingPathComponent("after-i18n-\(langCode)-\(name).png")
                    try png.write(to: url, options: .atomic)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "today-i18n-\(langCode)-\(name)-\(Int(size.width))x\(Int(size.height))"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    @MainActor func testTodaySnapshotsAtOwnerSize() throws {
        let today = Calendar.current.startOfDay(for: Date())
        var samples = [
            LAACalendarEvent(id: "meeting", title: "制作の打合せ", start: today.addingTimeInterval(10 * 3600),
                end: today.addingTimeInterval(11 * 3600), allDay: false, location: "オンライン"),
            LAACalendarEvent(id: "sync", title: "Team sync", start: today.addingTimeInterval(16.5 * 3600),
                end: today.addingTimeInterval(17 * 3600), allDay: false, location: "Studio"),
            LAACalendarEvent(id: "visit", title: "展示会", start: today.addingTimeInterval(86400),
                end: today.addingTimeInterval(2 * 86400), allDay: true, location: "東京")
        ]
        samples[0].googleID = "meeting"; samples[0].calendarId = "work@example.com"; samples[0].etag = "version"
        samples[0].notes = "新しい展示と制作の進め方を確認します。"
        samples[0].meetingLink = "https://meet.google.com/abc-defg-hij"
        samples[0].attendees = [.init(email: "guest@example.com", name: "参加者", response: "accepted")]
        samples[1].googleID = "sync"; samples[1].calendarId = "work@example.com"; samples[1].etag = "version"
        let calendars = [LAAGoogleCalendar(id: "work@example.com", title: "仕事", color: "#00585E", selected: true, writable: true)]

        let day = LAATodayCalendar(eventsForTesting: samples, calendarsForTesting: calendars); day.selectMode(.day)
        let week = LAATodayCalendar(eventsForTesting: samples, calendarsForTesting: calendars); week.selectMode(.week)
        let month = LAATodayCalendar(eventsForTesting: samples, calendarsForTesting: calendars); month.selectMode(.month)
        let year = LAATodayCalendar(eventsForTesting: samples, calendarsForTesting: calendars); year.selectMode(.year)
        let agenda = LAATodayCalendar(eventsForTesting: samples, calendarsForTesting: calendars); agenda.selectMode(.list)

        let paymentsStore = LAATodayPaymentsStore()
        paymentsStore.setForTesting(items: [
            LAARecurringPayment(id: "contract:claude-subscription", source: .ledger, editable: false, name: "Claude（Ultra）", plan: "Ultra", category: "ai", iconKey: "claude", amount: 220, currency: "USD", billingYen: 34100, monthlyYen: 34100, cadence: "monthly", billingDay: 10, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []),
            LAARecurringPayment(id: "contract:google-ai-ultra", source: .ledger, editable: false, name: "Google AI Ultra（20x）", plan: "30 TB", category: "ai", iconKey: "google", amount: 32000, currency: "JPY", billingYen: 32000, monthlyYen: 32000, cadence: "monthly", billingDay: 28, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []),
            LAARecurringPayment(id: "contract:cloudflare:laa-inc-registrar", source: .ledger, editable: false, name: "Cloudflare Registrar", plan: ".com", category: "cloud", iconKey: "cloudflare", amount: 10.46, currency: "USD", billingYen: 1621, monthlyYen: 135, cadence: "monthly", billingDay: 11, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []),
            LAARecurringPayment(id: "contract:softbank", source: .ledger, editable: false, name: "ソフトバンク", plan: "通信プラン", category: "telecom", iconKey: "softbank", amount: 10000, currency: "JPY", billingYen: 10000, monthlyYen: 10000, cadence: "monthly", billingDay: 15, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []),
            LAARecurringPayment(id: "pay_yt", source: .personal, editable: true, name: "YouTube Premium", plan: "個人", category: "media", iconKey: "youtube", amount: 1280, currency: "JPY", billingYen: 1280, monthlyYen: 1280, cadence: "monthly", billingDay: 5, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []),
            LAARecurringPayment(id: "pay_x", source: .personal, editable: true, name: "X Premium", plan: "Plus", category: "media", iconKey: "x", amount: 980, currency: "JPY", billingYen: 980, monthlyYen: 980, cadence: "monthly", billingDay: 11, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []),
        ], selectedDay: 11)

        let routineStore = LAATodayRoutineStore()
        routineStore.setForTesting(tags: LAAOwnerRoutineTag.defaultTags, activeTagID: "weekday", items: [
            LAAOwnerRoutineItem(id: "r1", period: "起床後", time: "06:30", name: "起床・光・水", action: "水を飲む", firstStep: "水を1杯", goalId: nil, status: "adopted", durationMinutes: 30),
            LAAOwnerRoutineItem(id: "r2", period: "午前", time: "07:30", name: "通勤は学習", action: "読書30分", firstStep: "1ページ開く", goalId: nil, status: "adopted", durationMinutes: 60),
            LAAOwnerRoutineItem(id: "r3", period: "午前", time: "09:00", name: "本業は社長の仕事として", action: "引継ぎと知見共有", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 180),
            LAAOwnerRoutineItem(id: "r4", period: "昼", time: "12:30", name: "昼食と歩行", action: "食後に10分歩く", firstStep: "5分歩く", goalId: nil, status: "adopted", durationMinutes: 45),
            LAAOwnerRoutineItem(id: "r5", period: "午後", time: "15:00", name: "立つ・水", action: "50分ごとに立つ", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 30),
            LAAOwnerRoutineItem(id: "r6", period: "夜", time: "19:00", name: "食事・入浴・身体ケア", action: "ストレッチとケア", firstStep: "入浴する", goalId: nil, status: "adopted", durationMinutes: 60),
            LAAOwnerRoutineItem(id: "r7", period: "週3回", time: nil, name: "筋トレ", action: "自重サーキット", firstStep: "7分だけ", goalId: nil, status: "adopted", durationMinutes: nil),
            LAAOwnerRoutineItem(id: "r8", period: "平日", time: nil, name: "英語に触れる", action: "英語5分", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: nil),
        ], checkedIDs: ["r1", "r2"])

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let insets = previous?.safeAreaInsets ?? .zero
        let views: [(String, Bool, AnyView)] = [
            ("day", true, AnyView(LAATodayView(snapshot: day, section: .schedule))),
            ("week", true, AnyView(LAATodayView(snapshot: week, section: .schedule))),
            ("month", true, AnyView(LAATodayView(snapshot: month, section: .schedule))),
            ("year", true, AnyView(LAATodayView(snapshot: year, section: .schedule))),
            ("agenda", true, AnyView(LAATodayView(snapshot: agenda, section: .schedule))),
            ("payments", true, AnyView(LAATodayView(snapshot: day, section: .payments, paymentsSnapshot: paymentsStore))),
            ("routine", true, AnyView(LAATodayView(snapshot: day, section: .routine, routineSnapshot: routineStore))),
            ("empty", true, AnyView(LAATodayView(snapshot: LAATodayCalendar(eventsForTesting: []), section: .schedule))),
            ("detail", false, AnyView(LAACalendarDetail(event: samples[0], calendars: calendars, changed: {}))),
            ("editor", false, AnyView(LAACalendarEditor(event: samples[0], calendars: calendars, date: today, saved: {})))
        ]
        let glassTabs = LAATab.destinations.map { LAAGlassTab($0, title: $0.title, icon: $0.icon) }
        let outDir = ProcessInfo.processInfo.environment["LAA_SNAPSHOT_OUT_DIR"]
        for (name, showsTabBar, view) in views {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let root: AnyView
                if showsTabBar {
                    root = AnyView(
                        NavigationStack { view }
                            .environment(\.laaTabBarVisible, true)
                            .laaGlassTabBar(glassTabs, selection: .constant(.today), isExpanded: .constant(false),
                                            isHidden: false, app: .owner(version: "")) {
                                EmptyView()
                            }
                    )
                } else {
                    root = AnyView(NavigationStack { view })
                }
                let host = UIHostingController(rootView: root
                    .environmentObject(LAABridgeSession(statusForTesting: .paired))
                    .environment(\.laaDesktop, false)
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                    .environment(\.laaPalette, LAAPalette(theme: LAAThemeSets.set(id: nil), dark: style == .dark, increasedContrast: false))
                    .preferredColorScheme(style == .dark ? .dark : .light))
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 440 + insets.left + insets.right, height: 956)
                window.traitOverrides.horizontalSizeClass = .compact
                window.traitOverrides.userInterfaceStyle = style
                window.rootViewController = host
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                host.view.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
                let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                let crop = CGRect(x: host.view.safeAreaInsets.left * 3, y: 0, width: 1320, height: 2868)
                let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop))
                let image = UIImage(cgImage: cgImage, scale: 3, orientation: .up)
                XCTAssertEqual(image.size, CGSize(width: 440, height: 956))
                if let outDir, !outDir.isEmpty, let png = image.pngData() {
                    let styleName = style == .dark ? "dark" : "light"
                    let url = URL(fileURLWithPath: outDir).appendingPathComponent("after-iphone-\(name)-\(styleName).png")
                    try png.write(to: url, options: .atomic)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "today-glass-\(name)-\(style == .dark ? "dark" : "light")-440x956"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}

/// The day grid is drawn from the width it measures. It once measured itself, and every phone narrower than
/// 440 pt kept a 440 pt page whose edges ran off the screen.
final class LAATodayPhoneWidthTests: XCTestCase {
    @MainActor func testTheDayTakesTheWidthItIsOffered() {
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let event = LAACalendarEvent(id: "width", title: "朝会・スタンドアップ", start: noon, end: noon.addingTimeInterval(2700),
                                     allDay: false, location: nil)
        for events in [[event], []] {
            for screen: CGFloat in [375, 390, 402, 440] {
                let offered = screen - 2 * CGFloat(screen >= 430 ? LAASpace.s24 : LAASpace.s16)
                let host = UIHostingController(rootView: LAATodayDayTimelineView(
                    day: noon, events: events, canReportEmpty: true, calendars: [], selectedEventID: nil, onSelect: { _ in }
                ))
                XCTAssertEqual(host.sizeThatFits(in: CGSize(width: offered, height: 700)).width, offered, accuracy: 0.5,
                               "\(screen) pt phone, \(events.count) events")
            }
        }
    }
}
#endif
