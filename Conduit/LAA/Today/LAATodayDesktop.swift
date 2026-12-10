#if LAA_BUILD
import LAAKit
import SwiftUI

/// Today on the Mac: persistent 3-internal-tab switcher (`予定 / 支払い / ルーティン`),
/// cohesive CollectUI Liquid Glass calendar header & agenda column on the left,
/// and the selected event or spacious Day / Week / Month / Year canvas on the right.
struct LAATodayDesktopView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Binding var section: LAATodaySection
    @ObservedObject var calendar: LAATodayCalendar
    @ObservedObject var payments: LAATodayPaymentsStore
    @ObservedObject var routine: LAATodayRoutineStore
    @ObservedObject var goals: LAATodayGoalsStore
    @Binding var selectedEventID: String?
    @Binding var showNewEvent: Bool
    @Binding var paymentsCreateID: Int
    @Binding var routineCreateID: Int
    @Binding var goalsCreateID: Int
    let onConnect: () -> Void
    let openBrain: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var hoveredEventID: String?
    @State private var hoveredDay: Date?
    @FocusState private var listFocused: Bool

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var selectedEvent: LAACalendarEvent? {
        guard let selectedEventID else { return nil }
        return calendar.events.first { $0.id == selectedEventID || $0.googleID == selectedEventID }
    }

    private var days: [Date] {
        let cal = Calendar.current
        switch calendar.mode {
        case .day, .month, .year:
            return [cal.startOfDay(for: calendar.selectedDate)]
        case .week:
            return LAACalendarMode.weekDays(containing: calendar.selectedDate, calendar: cal)
        case .list:
            return LAACalendarMode.agendaDays(events: calendar.events, now: calendar.selectedDate, calendar: cal)
        }
    }

    var body: some View {
        Group {
            switch section {
            case .schedule:
                if calendar.mode == .day {
                    scheduleDaySplit
                } else {
                    scheduleSplit
                }
            case .payments:
                VStack(alignment: .leading, spacing: 0) {
                    desktopTopHeader
                    Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                    LAATodayPaymentsView(
                        store: payments,
                        createID: paymentsCreateID,
                        onCreateConsumed: { paymentsCreateID = 0 },
                        onConnect: onConnect
                    )
                }
            case .routine:
                VStack(alignment: .leading, spacing: 0) {
                    desktopTopHeader
                    LAATodayRoutineView(
                        store: routine,
                        createID: routineCreateID,
                        onCreateConsumed: { routineCreateID = 0 },
                        onConnect: onConnect
                    )
                }
            case .goals:
                VStack(alignment: .leading, spacing: 0) {
                    desktopTopHeader
                    Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                    LAATodayGoalsView(
                        store: goals,
                        createID: goalsCreateID,
                        onCreateConsumed: { goalsCreateID = 0 },
                        onConnect: onConnect
                    )
                }
            }
        }
        .background(LAAColor.background)
        .accessibilityIdentifier("laa.today.desktop")
    }

    /// Computes primary timeline column width on Mac so 3 columns (>= 150 Mac pt each) fit cleanly
    /// at 1280px beside the right detail column, while shrinking gracefully on 900px windows.
    static func timelineColumnWidth(available: CGFloat) -> CGFloat {
        let scale = LAAType.platformScale
        let minDetail: CGFloat = 280 * scale
        let idealTimeline: CGFloat = 648 * scale
        let desired = min(idealTimeline, max(420 * scale, (available * 0.62).rounded(.down)))
        return min(desired, max(340 * scale, available - minDetail))
    }

    private var scheduleDaySplit: some View {
        let scale = LAAType.platformScale
        return GeometryReader { proxy in
            let primaryWidth = Self.timelineColumnWidth(available: proxy.size.width)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    VStack(alignment: .leading, spacing: LAASpace.s12) {
                        LAATabHeaderRow(title: LAACopy.tabTitle(.today), identifier: "laa.today.title")
                        LAATodaySectionSelector(selection: $section)
                        compactDayHeaderBar(scale: scale)
                        if let message = calendar.errorMessage {
                            LAAInlineFailure(reason: message) { Task { await calendar.refresh(bridge: bridge) } }
                                .accessibilityIdentifier("laa.today.error")
                        }
                        if calendar.skippedCount > 0 {
                            Text(verbatim: "読み取れない予定を\(calendar.skippedCount)件除外しました。")
                                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                        }
                    }
                    .padding(.horizontal, LAASpacing.horizontal)
                    .padding(.top, LAATabHeaderLayout.topInsetMac)

                    if calendar.isLoading && !calendar.loaded {
                        LAALoadingDots()
                            .padding(.horizontal, LAASpacing.horizontal)
                    }

                    if bridge.status != .paired && !calendar.loaded {
                        unpairedInlinePrompt
                            .padding(.horizontal, LAASpacing.horizontal)
                        Spacer(minLength: 0)
                    } else {
                        LAATodayDayTimelineView(
                            day: calendar.selectedDate,
                            events: calendar.events,
                            calendars: calendar.calendars,
                            selectedEventID: selectedEvent?.id,
                            onSelect: { selectedEventID = $0.id }
                        )
                        .padding(.horizontal, LAASpacing.horizontal)
                    }
                }
                .frame(width: primaryWidth)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(LAAColor.background)
                .accessibilityIdentifier("laa.today.desktop.list")
                .focusable()
                .focused($listFocused)
                .onAppear { listFocused = true }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.escape) { selectedEventID = nil; return .handled }
                .laaMacSectionCommands(LAAMacSectionCommands(
                    newTitle: LAACopy.Today.addEvent,
                    newShortcut: "n",
                    newModifiers: [.command, .shift],
                    canCreate: calendar.calendars.contains(where: \.writable),
                    create: { showNewEvent = true },
                    canReload: true,
                    reload: { Task { await calendar.refresh(bridge: bridge) } }
                ))

                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(width: LAAStroke.rule)
                    .accessibilityHidden(true)

                Group {
                    if let selectedEvent {
                        LAACalendarDetail(event: selectedEvent, calendars: calendar.calendars, changed: {
                            Task { await calendar.refresh(bridge: bridge) }
                        }, onClose: { selectedEventID = nil })
                    } else {
                        LAAMacEmptyDetail(symbol: "calendar", title: LAACopy.macNoEventTitle)
                            .background(LAAColor.background)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: calendar.events.map(\.id), initial: true) { _, ids in
            guard calendar.loaded, let selectedEventID else { return }
            let matches = ids.contains(selectedEventID) || calendar.events.contains { $0.googleID == selectedEventID }
            if !matches { self.selectedEventID = nil }
        }
    }

    private func compactDayHeaderBar(scale: CGFloat) -> some View {
        let isViewingToday = calendar.isViewingToday()
        return HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8 * scale) {
                Text(verbatim: LAATodayTimelineMetrics.compactDateTitle(calendar.selectedDate))
                    .laaTextStyle(.body)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.text)
                    .accessibilityIdentifier("laa.today.calendar.largeDate")
                Text(verbatim: LAATodayTimelineMetrics.compactWeekdayTitle(calendar.selectedDate))
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }

            LAAGlassClusterScope(spacing: LAASpace.s8) {
                HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
                    if !isViewingToday {
                        Button {
                            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                                calendar.jumpToToday()
                                selectedEventID = nil
                            }
                        } label: {
                            Text(verbatim: LAACopy.Today.todayBadge)
                                .laaTextStyle(.note)
                                .fontWeight(.semibold)
                                .foregroundStyle(LAAColor.link)
                                .padding(.horizontal, LAASpace.s8)
                                .frame(minHeight: LAAControl.Mac.hitArea * scale)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(LAATactilePressButtonStyle())
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                        .accessibilityIdentifier("laa.today.header.jumpToday")
                    }

                    LAAGlassButtonGroup {
                        LAAChromeIconButton(icon: .back, label: "Previous", identifier: "laa.today.calendar.previous",
                                            tint: LAAColor.secondaryText, onGlass: true) {
                            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                                moveDay(-1)
                            }
                        }
                        LAAGlassGroupDivider()
                        LAAChromeIconButton(systemName: "chevron.right", label: "Next", identifier: "laa.today.calendar.next",
                                            tint: LAAColor.secondaryText, onGlass: true) {
                            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                                moveDay(1)
                            }
                        }
                    }

                    Spacer(minLength: LAASpace.s8)

                    LAATodayCalendarModeDock(
                        calendar: calendar,
                        onSelectMode: { mode in calendar.selectMode(mode) },
                        onToggleAgenda: { calendar.toggleAgendaList() },
                        onJumpToday: {
                            calendar.jumpToToday()
                            selectedEventID = nil
                        }
                    )
                }
                .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: isViewingToday)
            }
        }
        .frame(minHeight: 32 * scale)
    }

    private func moveDay(_ delta: Int) {
        if let next = Calendar.current.date(byAdding: .day, value: delta, to: calendar.selectedDate) {
            calendar.selectedDate = next
            selectedEventID = nil
        }
    }

    private var desktopTopHeader: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            LAATabHeaderRow(title: LAACopy.tabTitle(.today), identifier: "laa.today.title")
            LAATodaySectionSelector(selection: $section)
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.top, LAATabHeaderLayout.topInsetMac)
        .padding(.bottom, LAASpace.s12)
    }

    private var scheduleSplit: some View {
        LAAMacListDetail(listWidth: 440) {
            VStack(spacing: 0) {
                controls
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: LAASpacing.section) {
                        if calendar.isLoading && !calendar.loaded { LAALoadingDots() }
                        if bridge.status != .paired && !calendar.loaded {
                            unpairedInlinePrompt
                        } else {
                            ForEach(days, id: \.timeIntervalSince1970) { day in daySection(day) }
                        }
                    }
                    .padding(LAASpacing.horizontal)
                }
            }
            .background(LAAColor.background)
            .accessibilityIdentifier("laa.today.desktop.list")
            .focusable()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.escape) { selectedEventID = nil; return .handled }
            // An event is not the window's one new thing — ⇧⌘N keeps ⌘N free
            // for the menu's per-section new item, and ⌘R reloads from the
            // menu like every other section.
            .laaMacSectionCommands(LAAMacSectionCommands(
                newTitle: LAACopy.Today.addEvent,
                newShortcut: "n",
                newModifiers: [.command, .shift],
                canCreate: calendar.calendars.contains(where: \.writable),
                create: { showNewEvent = true },
                canReload: true,
                reload: { Task { await calendar.refresh(bridge: bridge) } }
            ))
        } detail: {
            detail
        }
        .onChange(of: calendar.events.map(\.id), initial: true) { _, ids in
            if let selectedEventID, !ids.contains(selectedEventID) { self.selectedEventID = nil }
        }
        .onChange(of: calendar.mode) { _, mode in
            if mode == .month || mode == .year { selectedEventID = nil }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            LAATabHeaderRow(title: LAACopy.tabTitle(.today), identifier: "laa.today.title")
            LAATodaySectionSelector(selection: $section)

            LAATodayCalendarHeaderCard(
                calendar: calendar,
                onMovePeriod: moveDate,
                onJumpToday: {
                    calendar.jumpToToday()
                    selectedEventID = nil
                },
                onSelectDate: { date in
                    calendar.selectedDate = date
                    selectedEventID = nil
                }
            )

            LAATodayCalendarModeDock(
                calendar: calendar,
                onSelectMode: { mode in calendar.selectMode(mode) },
                onToggleAgenda: { calendar.toggleAgendaList() },
                onJumpToday: {
                    calendar.jumpToToday()
                    selectedEventID = nil
                }
            )

            if let message = calendar.errorMessage {
                LAAInlineFailure(reason: message) { Task { await calendar.refresh(bridge: bridge) } }
                    .accessibilityIdentifier("laa.today.error")
            }
            if calendar.skippedCount > 0 {
                Text(verbatim: "読み取れない予定を\(calendar.skippedCount)件除外しました。")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            }
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.top, LAATabHeaderLayout.topInsetMac)
        .padding(.bottom, LAASpacing.horizontal)
    }

    private var unpairedInlinePrompt: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            Text(verbatim: LAACopy.macOffline)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: "設定からMacに接続してください")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Button(action: onConnect) { Text(verbatim: LAACopy.WorkTab.connect) }
                .laaGlassButton(prominent: true)
                .accessibilityIdentifier("work.connect")
        }
        .padding(.vertical, LAASpace.s16)
    }

    private func daySection(_ day: Date) -> some View {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
        let events = calendar.events.filter { $0.overlaps(start: day, end: end) }
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            LAASectionHeader(Calendar.current.isDateInToday(day)
                 ? LAACopy.Today.todayBadge + " · " + LAADateText.string(day, .day)
                 : LAADateText.string(day, .day))
            if events.isEmpty {
                LAAEmptyState(message: LAACopy.Today.noEvents)
            } else {
                LAAListSurface {
                    ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                        if index > 0 { LAAListDivider() }
                        eventRow(event)
                    }
                }
            }
        }
    }

    private func eventRow(_ event: LAACalendarEvent) -> some View {
        Button { selectedEventID = event.id } label: {
            HStack(alignment: .top, spacing: LAASpace.s12) {
                RoundedRectangle(cornerRadius: LAARadius.small)
                    .fill(LAATodayCalendarPalette.accent(for: event, in: calendar.calendars))
                    .frame(width: 4)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: event.allDay ? LAACopy.Today.allDay : LAADateText.string(event.start, .time) + "–" + LAADateText.string(event.end, .time))
                        .laaTextStyle(.secondary)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: event.title).laaTextStyle(.rowTitle)
                        .foregroundStyle(LAAColor.text).lineLimit(2)
                    if let location = event.location, !location.isEmpty {
                        Text(verbatim: location).laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LAASpace.s16)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .padding(.vertical, LAASpace.s8)
            .background(rowBackground(event.id))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredEventID = $0 ? event.id : (hoveredEventID == event.id ? nil : hoveredEventID) }
        .accessibilityAddTraits(selectedEventID == event.id ? .isSelected : [])
        .accessibilityIdentifier("laa.calendar.event.\(event.googleID ?? event.id)")
    }

    @ViewBuilder private var detail: some View {
        if let selectedEvent {
            LAACalendarDetail(event: selectedEvent, calendars: calendar.calendars, changed: {
                Task { await calendar.refresh(bridge: bridge) }
            }, onClose: { selectedEventID = nil })
        } else {
            switch calendar.mode {
            case .day:
                LAATodayDayTimelineView(
                    day: calendar.selectedDate,
                    events: calendar.events,
                    calendars: calendar.calendars,
                    selectedEventID: selectedEventID,
                    onSelect: { selectedEventID = $0.id }
                )
                .padding(.horizontal, LAASpace.s24)
                .padding(.vertical, LAASpace.s16)
                .background(LAAColor.background)
            case .week:
                LAATodayWeekMatrixView(
                    selectedDate: calendar.selectedDate,
                    events: calendar.events,
                    calendars: calendar.calendars,
                    onSelectDay: { date in
                        calendar.selectedDate = date
                        selectedEventID = nil
                    },
                    onSelectEvent: { selectedEventID = $0.id }
                )
                .padding(.horizontal, LAASpace.s24)
                .padding(.vertical, LAASpace.s16)
                .background(LAAColor.background)
            case .month:
                monthOverview
            case .year:
                LAATodayYearOverviewView(
                    selectedDate: calendar.selectedDate,
                    events: calendar.events,
                    onSelectMonth: { monthStart in
                        let cal = Calendar.current
                        calendar.selectedDate = cal.isDate(monthStart, equalTo: Date(), toGranularity: .month) ? Date() : monthStart
                        calendar.selectMode(.month)
                    }
                )
                .padding(.horizontal, LAASpace.s24)
                .padding(.vertical, LAASpace.s16)
                .background(LAAColor.background)
            case .list:
                if let message = calendar.errorMessage {
                    VStack(spacing: LAASpace.s12) {
                        Image(systemName: "calendar.badge.exclamationmark")
                            .font(.system(size: 36, weight: .light)).foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: message).multilineTextAlignment(.center).foregroundStyle(LAAColor.text)
                        Button { Task { await calendar.refresh(bridge: bridge) } } label: { Text(verbatim: "Retry") }
                            .laaGlassButton(prominent: true)
                    }
                    .padding(LAASpace.s32).frame(maxWidth: 560)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LAAMacEmptyDetail(symbol: "calendar", title: LAACopy.macNoEventTitle)
                }
            }
        }
    }

    private var monthOverview: some View {
        let monthRange = LAACalendarMode.month.range(containing: calendar.selectedDate)
        let days = (0..<42).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: monthRange.start) }
        let eventsByDay = LAATodayMonthLayout.eventsByDay(calendar.events, days: days)
        let month = LAADateText.string(calendar.selectedDate, .yearMonth)
        return GeometryReader { proxy in
            let metrics = LAATodayMonthLayout.metrics(for: proxy.size)
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    Text(verbatim: month).font(LAAType.title(month)).foregroundStyle(LAAColor.text)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 1) {
                        ForEach(["日", "月", "火", "水", "木", "金", "土"], id: \.self) { symbol in
                            Text(verbatim: symbol).laaTextStyle(.secondary).fontWeight(.semibold)
                                .foregroundStyle(LAAColor.secondaryText)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(LAAColor.subtleSurface)
                        }
                        ForEach(days, id: \.timeIntervalSince1970) { day in
                            monthCell(day,
                                      events: eventsByDay[day] ?? [],
                                      inMonth: Calendar.current.isDate(day, equalTo: calendar.selectedDate, toGranularity: .month),
                                      metrics: metrics)
                        }
                    }
                    .background(LAAColor.separator)
                    .clipShape(RoundedRectangle(cornerRadius: LAARadius.card))
                    .overlay(RoundedRectangle(cornerRadius: LAARadius.card).stroke(LAAColor.separator, lineWidth: LAAStroke.rule))
                    .accessibilityIdentifier("laa.today.month.grid")
                }
                .padding(.horizontal, metrics.horizontalPadding)
                .padding(.vertical, LAASpace.s24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(LAAColor.background)
        }
    }

    private func monthCell(_ day: Date, events: [LAACalendarEvent], inMonth: Bool,
                           metrics: LAATodayMonthLayout.Metrics) -> some View {
        let selected = Calendar.current.isDate(day, inSameDayAs: calendar.selectedDate)
        let today = Calendar.current.isDateInToday(day)
        let displayed = LAATodayMonthLayout.displayedEvents(total: events.count, slots: metrics.visibleEventSlots)
        return Button {
            calendar.selectedDate = day; selectedEventID = nil
        } label: {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                HStack(spacing: LAASpace.s4) {
                    Text(verbatim: LAADateText.string(day, .dayNumber))
                        .monospacedDigit()
                        .laaTextStyle(.body).fontWeight(selected || today ? .semibold : .regular)
                        .foregroundStyle(selected ? LAAColor.filledButtonText
                                         : (today ? LAAColor.link : (inMonth ? LAAColor.text : LAAColor.secondaryText.opacity(0.55))))
                        .frame(minWidth: 26, minHeight: 26)
                        .background {
                            if selected { Circle().fill(LAAColor.filledButton) }
                            else if today { Circle().fill(LAAColor.selectionFill) }
                        }
                    Spacer(minLength: 0)
                }
                if displayed.shown > 0 {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(events.prefix(displayed.shown)) { event in
                            let tint = LAATodayCalendarPalette.cardTint(for: event, in: calendar.calendars, colorScheme: colorScheme)
                            HStack(spacing: LAASpace.s4) {
                                RoundedRectangle(cornerRadius: LAARadius.small)
                                    .fill(LAATodayCalendarPalette.accent(for: event, in: calendar.calendars))
                                    .frame(width: 3, height: 12)
                                    .accessibilityHidden(true)
                                Text(verbatim: event.title)
                                    .laaTextStyle(.note)
                                    .foregroundStyle(inMonth ? LAAColor.text : LAAColor.secondaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, LAASpace.s4)
                            .padding(.vertical, 2)
                            .background(tint, in: RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous))
                        }
                    }
                }
                if displayed.overflow > 0 {
                    Text(verbatim: displayed.shown > 0 ? "+\(displayed.overflow)件" : "\(displayed.overflow)件")
                        .laaTextStyle(.note)
                        .foregroundStyle(displayed.shown > 0 ? LAAColor.secondaryText : LAAColor.link)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(LAASpace.s8)
            .frame(maxWidth: .infinity, minHeight: metrics.cellHeight, alignment: .topLeading)
            .background(cellBackground(day: day, selected: selected, today: today))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredDay = $0 ? day : (hoveredDay == day ? nil : hoveredDay) }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: LAADateText.string(day, .day) + " · \(events.count)件"))
    }

    private func cellBackground(day: Date, selected: Bool, today: Bool) -> Color {
        if selected { return LAAColor.selectionFill }
        if hoveredDay == day || today { return LAAColor.subtleSurface }
        return LAAColor.background
    }

    private func rowBackground(_ id: String) -> Color {
        if selectedEventID == id { return LAAColor.selectionFill }
        if hoveredEventID == id { return LAAColor.subtleSurface }
        return .clear
    }

    private func moveDate(_ direction: Int) {
        calendar.selectedDate = calendar.mode.step(calendar.selectedDate, by: direction)
        selectedEventID = nil
    }

    private func move(_ delta: Int) {
        let ids = calendar.events.map(\.id)
        let current = selectedEventID.flatMap { ids.firstIndex(of: $0) }
        if let next = LAAWorkDesktopList.next(current: current, count: ids.count, delta: delta) {
            selectedEventID = ids[next]
        }
    }
}

/// Pure layout and event-bucketing calculations for the Mac Today month grid.
/// Keeps the 7-column grid filling the detail pane at every desktop window size
/// instead of clamping it to prose reading width.
enum LAATodayMonthLayout {
    struct Metrics: Equatable {
        let horizontalPadding: CGFloat
        let gridWidth: CGFloat
        let columnWidth: CGFloat
        let cellHeight: CGFloat
        let visibleEventSlots: Int
    }

    static let minimumCellHeight: CGFloat = 76
    static let headerAndWeekdayAllowance: CGFloat = 148
    static let minimumEventListCellWidth: CGFloat = 112
    static let dayHeaderHeight: CGFloat = 34
    static let eventLineHeight: CGFloat = 22
    static let maximumEventTitles = 4
    private static let widePaneThreshold: CGFloat = 1100

    static func metrics(for containerSize: CGSize) -> Metrics {
        let horizontalPadding = containerSize.width >= widePaneThreshold ? LAASpacing.x8 : LAASpacing.x5
        let gridWidth = max(0, containerSize.width - horizontalPadding * 2)
        let columnWidth = max(0, (gridWidth - 6) / 7)
        let availableRowHeight = max(0, containerSize.height - headerAndWeekdayAllowance)
        let cellHeight = max(minimumCellHeight, floor(availableRowHeight / 6))
        let visibleEventSlots: Int
        if columnWidth < minimumEventListCellWidth {
            visibleEventSlots = 0
        } else {
            let raw = Int(floor((cellHeight - dayHeaderHeight) / eventLineHeight))
            visibleEventSlots = max(0, min(maximumEventTitles, raw))
        }
        return Metrics(
            horizontalPadding: horizontalPadding,
            gridWidth: gridWidth,
            columnWidth: columnWidth,
            cellHeight: cellHeight,
            visibleEventSlots: visibleEventSlots
        )
    }

    /// Splits `total` day events into inline titles and a remaining count.
    /// Never shows "+N件" without at least one title above it.
    static func displayedEvents(total: Int, slots: Int) -> (shown: Int, overflow: Int) {
        guard total > 0 else { return (0, 0) }
        guard slots > 0 else { return (0, total) }
        if total <= slots { return (total, 0) }
        if slots == 1 { return (0, total) }
        let shown = slots - 1
        return (shown, total - shown)
    }

    /// Indexes overlapping events for each day of the 42-cell grid in one pass.
    static func eventsByDay(_ events: [LAACalendarEvent], days: [Date],
                            calendar: Calendar = .current) -> [Date: [LAACalendarEvent]] {
        guard !events.isEmpty else { return [:] }
        var buckets: [Date: [LAACalendarEvent]] = [:]
        buckets.reserveCapacity(days.count)
        for day in days {
            guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let matching = events.filter { $0.overlaps(start: day, end: end) }
            if !matching.isEmpty { buckets[day] = matching }
        }
        return buckets
    }
}
#endif
