#if LAA_BUILD
import LAAKit
import SwiftUI

/// Today on the Mac: a persistent agenda column on the left, the selected
/// event (or a wide month overview) on the right.
struct LAATodayDesktopView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject var calendar: LAATodayCalendar
    @Binding var selectedEventID: String?
    @Binding var showNewEvent: Bool
    let openBrain: () -> Void
    @State private var hoveredEventID: String?
    @State private var hoveredDay: Date?
    @FocusState private var listFocused: Bool

    private var selectedEvent: LAACalendarEvent? {
        calendar.events.first { $0.id == selectedEventID }
    }

    private var days: [Date] {
        let calendarValue = Calendar.current
        if calendar.mode == .month { return [calendarValue.startOfDay(for: calendar.selectedDate)] }
        let range = calendar.mode.range(containing: calendar.selectedDate)
        let count = calendarValue.dateComponents([.day], from: range.start, to: range.end).day ?? 1
        let all = (0..<max(1, count)).compactMap { calendarValue.date(byAdding: .day, value: $0, to: range.start) }
        guard calendar.mode == .list else { return all }
        return LAACalendarMode.agendaDays(events: calendar.events, now: calendar.selectedDate)
    }

    var body: some View {
        LAAMacListDetail(listWidth: 440) {
            VStack(spacing: 0) {
                controls
                Rectangle().fill(LAAColor.separator).frame(height: 1)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: LAASpacing.section) {
                        if calendar.isLoading && !calendar.loaded { LAALoadingDots() }
                        ForEach(days, id: \.timeIntervalSince1970) { day in daySection(day) }

                    }.padding(LAASpacing.horizontal)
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
                newTitle: "Add Event",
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
        .accessibilityIdentifier("laa.today.desktop")
        .onChange(of: calendar.events.map(\.id), initial: true) { _, ids in
            if let selectedEventID, !ids.contains(selectedEventID) { self.selectedEventID = nil }
            if calendar.mode != .month, selectedEventID == nil, let first = calendar.events.first { selectedEventID = first.id }
        }
        .onChange(of: calendar.mode) { _, mode in
            if mode == .month { selectedEventID = nil }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            LAAScreenHeader(title: "Today", identifier: "laa.today.title")
            LAASegmentedControl(values: LAACalendarMode.visibleModes, selection: $calendar.mode, title: \.title, identifier: { "laa.calendar.mode." + $0.rawValue })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("laa.calendar.mode")

            if calendar.mode != .list {
            HStack(spacing: LAASpacing.x2) {
                Button { moveDate(-1) } label: {
                    LAAIconImage(.back, size: LAAType.iconButton.icon * LAAType.platformScale)
                        .frame(width: LAASpacing.minimumTouchTarget, height: LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "Back"))
                    .macTooltip("Back")
                DatePicker(selection: $calendar.selectedDate, displayedComponents: .date) {
                    Text(verbatim: "Date")
                }
                .labelsHidden()
                .frame(maxWidth: 190)
                Button { calendar.selectedDate = Date(); selectedEventID = nil } label: { Text(verbatim: "Today") }
                    .buttonStyle(.laaSecondary)
                Button { moveDate(1) } label: {
                    LAAIconImage(.back, size: LAAType.iconButton.icon * LAAType.platformScale)
                        .scaleEffect(x: -1, y: 1)
                        .frame(width: LAASpacing.minimumTouchTarget, height: LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "Next"))
                    .macTooltip("Next")
                Spacer(minLength: 0)
            }
            }

            if !calendar.calendars.isEmpty {
                LAASectionHeader("Calendar") {
                    ForEach(calendar.calendars) { item in
                        Button {
                            if calendar.selectedCalendarIDs.contains(item.id) { calendar.selectedCalendarIDs.remove(item.id) }
                            else { calendar.selectedCalendarIDs.insert(item.id) }
                        } label: {
                            Label { Text(verbatim: item.title) }
                            icon: { Image(systemName: calendar.selectedCalendarIDs.contains(item.id) ? "checkmark.circle.fill" : "circle") }
                        }
                    }
                }
            }

            if let message = calendar.errorMessage {
                LAAInlineFailure(reason: message) { Task { await calendar.refresh(bridge: bridge) } }
            }
            if calendar.skippedCount > 0 {
                Text(verbatim: "読み取れない予定を\(calendar.skippedCount)件除外しました。")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            }
        }
        .padding(LAASpacing.horizontal)
    }

    private func daySection(_ day: Date) -> some View {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
        let events = calendar.events.filter { $0.overlaps(start: day, end: end) }
        return VStack(alignment: .leading, spacing: LAASpacing.x2) {
            LAASectionHeader(Calendar.current.isDateInToday(day)
                 ? "今日 · " + LAADateText.string(day, .day)
                 : LAADateText.string(day, .day))
            if events.isEmpty {
                LAAEmptyState(message: "No Events")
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
            HStack(alignment: .top, spacing: LAASpacing.x3) {
                RoundedRectangle(cornerRadius: 4).fill(color(for: event)).frame(width: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: event.allDay ? "All Day" : LAADateText.string(event.start, .time) + "–" + LAADateText.string(event.end, .time))
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: event.title).laaTextStyle(.rowTitle)
                        .foregroundStyle(LAAColor.text).lineLimit(2)
                    if let location = event.location, !location.isEmpty {
                        Text(verbatim: location).laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LAASpacing.x4)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .padding(.vertical, 8)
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
        } else if calendar.mode == .month {
            monthOverview
        } else if let message = calendar.errorMessage {
            VStack(spacing: LAASpacing.x3) {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.system(size: 36, weight: .light)).foregroundStyle(LAAColor.secondaryText)
                Text(verbatim: message).multilineTextAlignment(.center).foregroundStyle(LAAColor.text)
                Button { Task { await calendar.refresh(bridge: bridge) } } label: { Text(verbatim: "Retry") }
                    .laaGlassButton(prominent: true)
            }
            .padding(LAASpacing.x8).frame(maxWidth: 560)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            LAAMacEmptyDetail(symbol: "calendar", title: LAACopy.macNoEventTitle)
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
                VStack(alignment: .leading, spacing: LAASpacing.x4) {
                    Text(verbatim: month).font(LAAType.title(month)).foregroundStyle(LAAColor.text)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 1) {
                        ForEach(["日", "月", "火", "水", "木", "金", "土"], id: \.self) { symbol in
                            Text(verbatim: symbol).laaTextStyle(.secondary).fontWeight(.semibold)
                                .foregroundStyle(LAAColor.secondaryText)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(LAAColor.surface)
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
                    .overlay(RoundedRectangle(cornerRadius: LAARadius.card).stroke(LAAColor.separator, lineWidth: 1))
                    .accessibilityIdentifier("laa.today.month.grid")
                }
                .padding(.horizontal, metrics.horizontalPadding)
                .padding(.vertical, LAASpacing.x6)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(LAAColor.surface)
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
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                HStack(spacing: LAASpacing.x1) {
                    Text(verbatim: LAADateText.string(day, .dayNumber))
                        .monospacedDigit()
                        .laaTextStyle(.body).fontWeight(selected || today ? .semibold : .regular)
                        .foregroundStyle(today ? LAAColor.link : (inMonth ? LAAColor.text : LAAColor.secondaryText.opacity(0.55)))
                    Spacer(minLength: 0)
                    if today {
                        Circle().fill(LAAColor.link).frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                }
                if displayed.shown > 0 {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(events.prefix(displayed.shown)) { event in
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(color(for: event))
                                    .frame(width: 3, height: 12)
                                    .accessibilityHidden(true)
                                Text(verbatim: event.title)
                                    .laaTextStyle(.note)
                                    .foregroundStyle(inMonth ? LAAColor.text : LAAColor.secondaryText)
                                    .lineLimit(1)
                            }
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
            .padding(LAASpacing.x2)
            // laa-design:allow oversized-button month-grid-cell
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
        return LAAColor.surface
    }

    private func rowBackground(_ id: String) -> Color {
        if selectedEventID == id { return LAAColor.selectionFill }
        if hoveredEventID == id { return LAAColor.subtleSurface }
        return .clear
    }

    private func moveDate(_ direction: Int) {
        let component: Calendar.Component = calendar.mode == .month ? .month : .day
        let step = calendar.mode == .week || calendar.mode == .list ? 7 : 1
        calendar.selectedDate = Calendar.current.date(byAdding: component, value: direction * step, to: calendar.selectedDate) ?? calendar.selectedDate
        selectedEventID = nil
    }

    private func move(_ delta: Int) {
        let ids = calendar.events.map(\.id)
        let current = selectedEventID.flatMap { ids.firstIndex(of: $0) }
        if let next = LAAWorkDesktopList.next(current: current, count: ids.count, delta: delta) {
            selectedEventID = ids[next]
        }
    }

    private func color(for event: LAACalendarEvent) -> Color {
        guard let hex = calendar.calendars.first(where: { $0.id == event.calendarId })?.color,
              let value = UInt(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { return LAAColor.link }
        // laa-design:allow hard-colour calendar-provided-event-colour
        return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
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
