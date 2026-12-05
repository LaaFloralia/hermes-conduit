#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - CollectUI Liquid Glass Header Card (Large Date + Today Indicator + 7-Day Week Strip)

/// Single cohesive Liquid Glass calendar surface anchored at the top of Today › 予定:
/// large date heading, unmistakable Today indicator / jump button, period steppers,
/// and the 7-day rounded-squircle Week Strip with event dots.
struct LAATodayCalendarHeaderCard: View {
    @ObservedObject var calendar: LAATodayCalendar
    let onMovePeriod: (Int) -> Void
    let onJumpToday: () -> Void
    let onSelectDate: (Date) -> Void

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var largeDateSize: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var stripNumberSize: CGFloat = 16
    @Namespace private var dayHighlight

    private var weekDays: [Date] {
        LAACalendarMode.weekDays(containing: calendar.selectedDate)
    }

    private var showsWeekStrip: Bool {
        calendar.mode == .day || calendar.mode == .list
    }

    private var isViewingToday: Bool {
        calendar.isViewingToday()
    }

    private var primaryDateTitle: String {
        let cal = Calendar.current
        switch calendar.mode {
        case .day, .list:
            return LAADateText.string(calendar.selectedDate, .monthDay)
        case .week:
            let days = weekDays
            guard let first = days.first, let last = days.last else {
                return LAADateText.string(calendar.selectedDate, .monthDay)
            }
            if cal.isDate(first, equalTo: last, toGranularity: .month) {
                return "\(LAADateText.string(first, .monthDay)) – \(LAADateText.string(last, .dayNumber))日"
            }
            let m1 = cal.component(.month, from: first), d1 = cal.component(.day, from: first)
            let m2 = cal.component(.month, from: last), d2 = cal.component(.day, from: last)
            return "\(m1)/\(d1) – \(m2)/\(d2)"
        case .month:
            return LAADateText.string(calendar.selectedDate, .yearMonth)
        case .year:
            let year = cal.component(.year, from: calendar.selectedDate)
            return "\(year)年"
        }
    }

    private var secondaryDateSubtitle: String? {
        let cal = Calendar.current
        let year = cal.component(.year, from: calendar.selectedDate)
        switch calendar.mode {
        case .day, .list:
            return "\(year)年 · \(LAADateText.string(calendar.selectedDate, .weekday))曜日"
        case .week:
            return "\(year)年"
        case .month, .year:
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            headerRow
            if showsWeekStrip {
                weekStrip
            }
        }
        .padding(.horizontal, LAASpace.s16)
        .padding(.vertical, LAASpace.s12)
        .laaGlass(in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous), interactive: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.calendar.header")
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: LAASpace.s8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: primaryDateTitle)
                    .font(LAAType.display(desktop ? largeDateSize * LAAType.platformScale : largeDateSize))
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityIdentifier("laa.today.calendar.largeDate")
                if let subtitle = secondaryDateSubtitle {
                    Text(verbatim: subtitle)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: LAASpace.s4)

            if isViewingToday {
                HStack(spacing: LAASpace.s4) {
                    Circle()
                        .fill(LAAColor.link)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(verbatim: LAACopy.Today.todayBadge)
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.link)
                }
                .padding(.horizontal, LAASpace.s8)
                .padding(.vertical, LAASpace.s4)
                .background(LAAColor.selectionFill, in: RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous))
                .accessibilityIdentifier("laa.today.indicator.today")
            } else {
                Button(action: onJumpToday) {
                    Text(verbatim: LAACopy.Today.todayBadge)
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.filledButtonText)
                        .padding(.horizontal, LAASpace.s12)
                        .padding(.vertical, LAASpace.s4)
                        .background(LAAColor.filledButton, in: RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous))
                        .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LAATactilePressButtonStyle())
                .accessibilityLabel(Text(verbatim: LAACopy.Today.jumpToToday))
                .accessibilityIdentifier("laa.today.header.jumpToday")
            }

            HStack(spacing: 0) {
                LAAChromeIconButton(icon: .back, label: "Previous", identifier: "laa.today.calendar.previous",
                                    tint: LAAColor.text, onGlass: true) {
                    onMovePeriod(-1)
                }
                LAAChromeIconButton(systemName: "chevron.right", label: "Next", identifier: "laa.today.calendar.next",
                                    tint: LAAColor.text, onGlass: true) {
                    onMovePeriod(1)
                }
            }
            .fixedSize()
        }
    }

    private var weekStrip: some View {
        let cal = Calendar.current
        let days = weekDays
        return HStack(spacing: LAASpace.s4) {
            ForEach(days, id: \.timeIntervalSince1970) { day in
                let selected = cal.isDate(day, inSameDayAs: calendar.selectedDate)
                let today = cal.isDateInToday(day)
                let hasEvents = dayHasEvents(day, calendar: cal)
                weekStripCell(day: day, selected: selected, today: today, hasEvents: hasEvents)
            }
        }
        .laaSwipeNavigationExcluded()
        .gesture(
            DragGesture(minimumDistance: 32, coordinateSpace: .local)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.25 else { return }
                    if value.translation.width < -36 { onMovePeriod(1) }
                    else if value.translation.width > 36 { onMovePeriod(-1) }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.weekstrip")
    }

    private func weekStripCell(day: Date, selected: Bool, today: Bool, hasEvents: Bool) -> some View {
        let dayID = LAADateText.string(day, .dateFile)
        return Button {
            if reduceMotion {
                onSelectDate(day)
            } else {
                withAnimation(.spring(response: LAAMotionToken.snappy.response,
                                      dampingFraction: LAAMotionToken.snappy.damping)) {
                    onSelectDate(day)
                }
            }
        } label: {
            VStack(spacing: 3) {
                Text(verbatim: LAADateText.string(day, .weekday))
                    .laaTextStyle(.note)
                    .foregroundStyle(selected ? LAAColor.filledButtonText.opacity(0.85)
                                     : (today ? LAAColor.link : LAAColor.secondaryText))
                    .lineLimit(1)
                Text(verbatim: LAADateText.string(day, .dayNumber))
                    .font(.system(size: desktop ? stripNumberSize * LAAType.platformScale : stripNumberSize,
                                  weight: selected || today ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(selected ? LAAColor.filledButtonText
                                     : (today ? LAAColor.link : LAAColor.text))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Circle()
                    .fill(hasEvents ? (selected ? LAAColor.filledButtonText : LAAColor.link) : Color.clear)
                    .frame(width: 4, height: 4)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, LAASpace.s8)
            .frame(maxWidth: .infinity)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                        .fill(LAAColor.filledButton)
                        .matchedGeometryEffect(id: "weekstrip.selected", in: dayHighlight)
                } else {
                    RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                        .fill(today ? LAAColor.selectionFill : LAAColor.subtleSurface)
                }
            }
            .overlay {
                if today && !selected {
                    RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                        .strokeBorder(LAAColor.link, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: LAADateText.string(day, .day) + (today ? " · " + LAACopy.Today.todayBadge : "")))
        .accessibilityIdentifier("laa.today.weekstrip.day.\(dayID)")
    }

    private func dayHasEvents(_ day: Date, calendar cal: Calendar) -> Bool {
        guard let end = cal.date(byAdding: .day, value: 1, to: day) else { return false }
        return calendar.events.contains { $0.overlaps(start: day, end: end) }
    }
}

// MARK: - CollectUI Floating Liquid Glass Calendar Mode Dock

/// CollectUI-inspired floating Liquid Glass bar holding:
/// 1. `[Agenda | Calendar]` layout toggle capsule
/// 2. `[D | W | M | Y]` mode selector capsule
/// 3. Contextual `[Today]` jump capsule when navigated away from today
/// Hosted in `.safeAreaInset(edge: .bottom)` so it always clears `LAAGlassTabBar`.
struct LAATodayCalendarModeDock: View {
    @ObservedObject var calendar: LAATodayCalendar
    let onSelectMode: (LAACalendarMode) -> Void
    let onToggleAgenda: () -> Void
    let onJumpToday: () -> Void

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var modeHighlight

    private var capsuleHeight: CGFloat {
        desktop ? 32 * LAAType.platformScale : LAATodayLayoutMetrics.modeDockVisualHeight
    }

    private var hitHeight: CGFloat {
        desktop ? LAAControl.Mac.hitArea * LAAType.platformScale : LAATodayLayoutMetrics.modeDockHeight
    }

    var body: some View {
        let isViewingToday = calendar.isViewingToday()
        LAAGlassCluster(spacing: LAASpace.s8) {
            HStack(spacing: LAASpace.s8) {
                agendaToggleCapsule
                periodModeCapsule
                if !isViewingToday {
                    todayJumpCapsule
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: LAAMotionToken.snappy.response,
                                                    dampingFraction: LAAMotionToken.snappy.damping),
                       value: isViewingToday)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.calendar.dock")
    }

    private var agendaToggleCapsule: some View {
        let isList = calendar.mode == .list
        return HStack(spacing: 2) {
            dockIconToggle(icon: .menu, label: "Agenda", identifier: "laa.calendar.mode.list", active: isList) {
                if !isList { animate { onSelectMode(.list) } }
            }
            dockIconToggle(icon: .calendar, label: "Calendar", identifier: "laa.calendar.mode.calendar", active: !isList) {
                if isList { animate { onToggleAgenda() } }
            }
        }
        .padding(.horizontal, LAASpace.s4)
        .frame(height: capsuleHeight)
        .laaGlassCapsule(interactive: true)
    }

    private func dockIconToggle(icon: LAAIcon, label: String, identifier: String,
                                active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LAAIconImage(icon, size: desktop ? LAAIconSize.inline * LAAType.platformScale : LAAIconSize.row,
                         selected: active)
                .foregroundStyle(active ? LAAColor.link : LAAColor.secondaryText)
                .frame(width: desktop ? 30 * LAAType.platformScale : 34,
                       height: capsuleHeight - LAASpace.s8)
                .background {
                    if active {
                        // laa-design:allow pill Active toggle inside OS glass capsule follows CollectUI and OS shape.
                        Capsule().fill(LAAColor.selectionFill)
                    }
                }
                .frame(minHeight: hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var periodModeCapsule: some View {
        HStack(spacing: 2) {
            ForEach(LAACalendarMode.calendarModes) { mode in
                let selected = calendar.mode == mode
                Button {
                    animate { onSelectMode(mode) }
                } label: {
                    Text(verbatim: mode.shortLabel)
                        .laaTextStyle(.secondary)
                        .fontWeight(selected ? .semibold : .medium)
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                        .frame(width: desktop ? 30 * LAAType.platformScale : 34,
                               height: capsuleHeight - LAASpace.s8)
                        .background {
                            if selected {
                                // laa-design:allow pill Active D/W/M/Y segment inside OS glass capsule follows CollectUI and OS shape.
                                Capsule()
                                    .fill(LAAColor.selectionFill)
                                    .matchedGeometryEffect(id: "calendar.mode.pill", in: modeHighlight)
                            }
                        }
                        .frame(minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: mode.title))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("laa.calendar.mode." + mode.rawValue)
            }
        }
        .padding(.horizontal, LAASpace.s4)
        .frame(height: capsuleHeight)
        .laaGlassCapsule(interactive: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.calendar.mode")
    }

    private var todayJumpCapsule: some View {
        Button {
            animate { onJumpToday() }
        } label: {
            Text(verbatim: LAACopy.Today.jumpToToday)
                .laaTextStyle(.secondary)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.link)
                .padding(.horizontal, LAASpace.s16)
                .frame(height: capsuleHeight)
                .laaGlassCapsule(interactive: true, tinted: true)
                .frame(minHeight: hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: LAACopy.Today.jumpToToday))
        .accessibilityIdentifier("laa.calendar.mode.today")
    }

    private func animate(_ work: () -> Void) {
        if reduceMotion {
            work()
        } else {
            withAnimation(.spring(response: LAAMotionToken.snappy.response,
                                  dampingFraction: LAAMotionToken.snappy.damping)) {
                work()
            }
        }
    }
}

// MARK: - CollectUI Day Timeline (`D`)

/// 24-hour vertical timeline matching CollectUI `frame_01` & `frame_14`:
/// dashed hour/half-hour hairlines, `now` pill + live line, all-day banner,
/// and overlap-packed tinted event cards.
struct LAATodayDayTimelineView: View {
    let day: Date
    let events: [LAACalendarEvent]
    let calendars: [LAAGoogleCalendar]
    let selectedEventID: String?
    let onSelect: (LAACalendarEvent) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.laaDesktop) private var desktop

    private var hourHeight: CGFloat { desktop ? 68 : 64 }
    private var gutterWidth: CGFloat { desktop ? 56 : 52 }

    var body: some View {
        let plan = LAATodayTimelineLayout.plan(events: events, for: day)
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            if !plan.allDay.isEmpty {
                allDayStrip(plan.allDay)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        if plan.allDay.isEmpty && plan.timed.isEmpty {
                            HStack(spacing: LAASpace.s8) {
                                Text(verbatim: LAACopy.Today.noEvents)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, LAASpace.s4)
                            .padding(.bottom, LAASpace.s8)
                        }
                        timelineGrid(plan: plan)
                    }
                    .padding(.vertical, LAASpace.s8)
                }
                .scrollIndicators(desktop ? .automatic : .hidden)
                .onAppear {
                    let target = LAATodayTimelineLayout.defaultScrollHour(events: events, now: Date(), on: day)
                    proxy.scrollTo("hour-\(target)", anchor: .top)
                }
                .onChange(of: Calendar.current.startOfDay(for: day)) { _, newDay in
                    let target = LAATodayTimelineLayout.defaultScrollHour(events: events, now: Date(), on: newDay)
                    proxy.scrollTo("hour-\(target)", anchor: .top)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.timeline")
    }

    private func allDayStrip(_ items: [LAACalendarEvent]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LAASpace.s8) {
                Text(verbatim: LAACopy.Today.allDay)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                ForEach(items) { event in
                    let accent = LAATodayCalendarPalette.accent(for: event, in: calendars)
                    let tint = LAATodayCalendarPalette.cardTint(for: event, in: calendars, colorScheme: colorScheme)
                    let border = LAATodayCalendarPalette.cardBorder(for: event, in: calendars, colorScheme: colorScheme)
                    Button { onSelect(event) } label: {
                        HStack(spacing: LAASpace.s4) {
                            RoundedRectangle(cornerRadius: LAARadius.small)
                                .fill(accent)
                                .frame(width: 3, height: 14)
                                .accessibilityHidden(true)
                            Text(verbatim: event.title)
                                .laaTextStyle(.secondary)
                                .fontWeight(.medium)
                                .foregroundStyle(LAAColor.text)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, LAASpace.s12)
                        .padding(.vertical, LAASpace.s8)
                        .background {
                            ZStack {
                                RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous).fill(LAAColor.surface)
                                RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous).fill(tint)
                                RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                                    .strokeBorder(border, lineWidth: LAAStroke.rule)
                            }
                        }
                    }
                    .buttonStyle(LAATactilePressButtonStyle())
                    .accessibilityIdentifier("laa.calendar.event.\(event.googleID ?? event.id)")
                }
            }
            .padding(.vertical, LAASpace.s4)
        }
    }

    private func timelineGrid(plan: LAATodayTimelineLayout.DayPlan) -> some View {
        let totalHeight = hourHeight * 24
        return ZStack(alignment: .topLeading) {
            // Hour rows & dashed hairlines
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    hourRow(hour)
                        .frame(height: hourHeight, alignment: .top)
                        .id("hour-\(hour)")
                }
            }

            // Positioned event cards
            GeometryReader { proxy in
                let canvasWidth = max(0, proxy.size.width - gutterWidth - LAASpace.s8)
                ForEach(plan.timed) { placed in
                    let topY = CGFloat(placed.startMinutes / 60.0) * hourHeight
                    let height = max(36, CGFloat(placed.durationMinutes / 60.0) * hourHeight - 2)
                    let colGap: CGFloat = LAASpace.s4
                    let colWidth = max(44, (canvasWidth - colGap * CGFloat(max(0, placed.columnCount - 1)))
                                       / CGFloat(max(1, placed.columnCount)))
                    let xOffset = gutterWidth + LAASpace.s8 + CGFloat(placed.column) * (colWidth + colGap)
                    timelineEventCard(placed.event, height: height)
                        .frame(width: colWidth, height: height, alignment: .topLeading)
                        .offset(x: xOffset, y: topY)
                }
            }
            .frame(height: totalHeight)

            // Current time "now" indicator
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let minutes = LAATodayTimelineLayout.nowMinutes(now: context.date, on: day) {
                    nowIndicator(y: CGFloat(minutes / 60.0) * hourHeight)
                }
            }
        }
        .frame(height: totalHeight)
    }

    private func hourRow(_ hour: Int) -> some View {
        let label = String(format: "%02d:00", hour)
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                Text(verbatim: label)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .frame(width: gutterWidth, alignment: .trailing)
                LAADashedRule(color: LAAColor.separator, dash: [3, 3])
            }
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: LAASpace.s8) {
                Color.clear.frame(width: gutterWidth, height: 1)
                LAADashedRule(color: LAAColor.separator.opacity(0.45), dash: [2, 4])
            }
            Spacer(minLength: 0)
        }
    }

    private func nowIndicator(y: CGFloat) -> some View {
        LAATodayTimelineNowIndicator(y: y, gutterWidth: gutterWidth)
    }

    private func timelineEventCard(_ event: LAACalendarEvent, height: CGFloat) -> some View {
        let accent = LAATodayCalendarPalette.accent(for: event, in: calendars)
        let tint = LAATodayCalendarPalette.cardTint(for: event, in: calendars, colorScheme: colorScheme)
        let border = LAATodayCalendarPalette.cardBorder(for: event, in: calendars, colorScheme: colorScheme)
        let isSelected = selectedEventID == event.id
        let timeRange = "\(LAADateText.string(event.start, .time)) – \(LAADateText.string(event.end, .time))"
        let compact = height < 54
        return Button { onSelect(event) } label: {
            VStack(alignment: .leading, spacing: compact ? 2 : LAASpace.s4) {
                HStack(alignment: .center, spacing: LAASpace.s8) {
                    LAAIconImage(.calendar, size: LAAIconSize.inline)
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    Text(verbatim: event.title)
                        .laaTextStyle(compact ? .secondary : .body)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(compact ? 1 : 2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: LAASpace.s4)
                    if compact {
                        Text(verbatim: timeRange)
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1)
                    }
                }
                if !compact {
                    HStack(spacing: LAASpace.s4) {
                        Image(systemName: "clock")
                            .font(.system(size: LAAType.canvas.label, weight: .regular))
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityHidden(true)
                        Text(verbatim: timeRange)
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1)
                    }
                }
                if height >= 84, let location = event.location, !location.isEmpty {
                    Text(verbatim: location)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LAASpace.s12)
            .padding(.vertical, compact ? LAASpace.s4 : LAASpace.s8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous).fill(LAAColor.surface)
                    RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous).fill(tint)
                    RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                        .strokeBorder(isSelected ? LAAColor.link : border, lineWidth: isSelected ? 2 : LAAStroke.rule)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: "\(event.title) · \(timeRange)"))
        .accessibilityIdentifier("laa.calendar.event.\(event.googleID ?? event.id)")
    }
}

/// Shared 24-hour dashed hairline rule used by both Schedule `D` and Routine timelines.
struct LAADashedRule: View {
    let color: Color
    let dash: [CGFloat]

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let y = size.height / 2
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 0.75, dash: dash))
        }
        .frame(height: 1)
        .accessibilityHidden(true)
    }
}

/// Shared hour row (`HH:00` + hour dashed hairline + half-hour dashed hairline) for Schedule `D` and Routine.
struct LAATodayTimelineHourRow: View {
    let hour: Int
    let gutterWidth: CGFloat

    var body: some View {
        let label = String(format: "%02d:00", hour)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                Text(verbatim: label)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .frame(width: gutterWidth, alignment: .trailing)
                LAADashedRule(color: LAAColor.separator, dash: [3, 3])
            }
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: LAASpace.s8) {
                Color.clear.frame(width: gutterWidth, height: 1)
                LAADashedRule(color: LAAColor.separator.opacity(0.45), dash: [2, 4])
            }
            Spacer(minLength: 0)
        }
    }
}

/// Shared live `Now` pill + horizontal accent rule for Schedule `D` and Routine timelines.
struct LAATodayTimelineNowIndicator: View {
    let y: CGFloat
    let gutterWidth: CGFloat

    var body: some View {
        HStack(spacing: LAASpace.s8) {
            Text(verbatim: LAACopy.Today.nowLabel)
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.link)
                .padding(.horizontal, LAASpace.s8)
                .padding(.vertical, 2)
                .background(LAAColor.selectionFill, in: RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                        .strokeBorder(LAAColor.link.opacity(0.35), lineWidth: LAAStroke.rule)
                }
                .frame(width: gutterWidth, alignment: .trailing)
            Rectangle()
                .fill(LAAColor.link)
                .frame(height: 1.5)
        }
        .offset(y: max(0, y - 10))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - CollectUI Week Horizontal Matrix (`W`)

/// 7-row horizontal timeline matrix matching CollectUI `frame_12`:
/// left squircle day tiles (`日`..`土`), right rounded 24h tracks (`03..21`) with
/// positioned horizontal event blocks and a vertical `now` indicator on today's row.
struct LAATodayWeekMatrixView: View {
    let selectedDate: Date
    let events: [LAACalendarEvent]
    let calendars: [LAAGoogleCalendar]
    let onSelectDay: (Date) -> Void
    let onSelectEvent: (LAACalendarEvent) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.laaDesktop) private var desktop

    private let ticks = [3, 6, 9, 12, 15, 18, 21]
    private var tileWidth: CGFloat { desktop ? 52 : 46 }

    var body: some View {
        let days = LAACalendarMode.weekDays(containing: selectedDate)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: LAASpace.s12) {
                hourTickHeader
                ForEach(days, id: \.timeIntervalSince1970) { day in
                    weekRow(day)
                }
            }
            .padding(.vertical, LAASpace.s8)
        }
        .scrollIndicators(desktop ? .automatic : .hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.weekmatrix")
    }

    private var hourTickHeader: some View {
        HStack(spacing: LAASpace.s8) {
            Color.clear.frame(width: tileWidth, height: 1)
            GeometryReader { proxy in
                ForEach(ticks, id: \.self) { hour in
                    let fraction = CGFloat(hour) / 24.0
                    Text(verbatim: String(format: "%02d", hour))
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .position(x: proxy.size.width * fraction, y: 8)
                }
            }
            .frame(height: 16)
        }
    }

    private func weekRow(_ day: Date) -> some View {
        let cal = Calendar.current
        let selected = cal.isDate(day, inSameDayAs: selectedDate)
        let today = cal.isDateInToday(day)
        let bars = LAATodayWeekMatrixLayout.bars(events: events, for: day)
        let rowHeight: CGFloat = max(56, CGFloat(min(3, bars.map(\.laneCount).max() ?? 1)) * 28 + 8)

        return HStack(spacing: LAASpace.s8) {
            Button { onSelectDay(day) } label: {
                VStack(spacing: 2) {
                    Text(verbatim: LAADateText.string(day, .weekday))
                        .laaTextStyle(.note)
                        .foregroundStyle(selected ? LAAColor.filledButtonText.opacity(0.85)
                                         : (today ? LAAColor.link : LAAColor.secondaryText))
                    Text(verbatim: LAADateText.string(day, .dayNumber))
                        .laaTextStyle(.body)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(selected ? LAAColor.filledButtonText
                                         : (today ? LAAColor.link : LAAColor.text))
                }
                .padding(.vertical, LAASpace.s8)
                .frame(width: tileWidth)
                .background(selected ? LAAColor.filledButton : (today ? LAAColor.selectionFill : LAAColor.subtleSurface),
                            in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous))
                .overlay {
                    if today && !selected {
                        RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                            .strokeBorder(LAAColor.link, lineWidth: 1.5)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel(Text(verbatim: LAADateText.string(day, .day)))

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                    .fill(LAAColor.subtleSurface)
                    .overlay {
                        Canvas { context, size in
                            for hour in ticks {
                                let x = size.width * CGFloat(hour) / 24.0
                                var line = Path()
                                line.move(to: CGPoint(x: x, y: 4))
                                line.addLine(to: CGPoint(x: x, y: size.height - 4))
                                context.stroke(line, with: .color(LAAColor.separator.opacity(0.45)), lineWidth: 0.75)
                            }
                        }
                    }

                GeometryReader { proxy in
                    let trackW = proxy.size.width
                    let lanes = max(1, min(3, bars.map(\.laneCount).max() ?? 1))
                    let laneH = max(24, (rowHeight - 8 - CGFloat(lanes - 1) * 4) / CGFloat(lanes))

                    ForEach(bars.filter { $0.lane < 3 }) { bar in
                        let x = CGFloat(bar.startFraction) * trackW
                        let rawWidth = CGFloat(bar.endFraction - bar.startFraction) * trackW - 2
                        let w = max(16, rawWidth)
                        let y = 4 + CGFloat(bar.lane) * (laneH + 4)
                        let accent = LAATodayCalendarPalette.accent(for: bar.event, in: calendars)
                        let tint = LAATodayCalendarPalette.cardTint(for: bar.event, in: calendars, colorScheme: colorScheme)
                        let border = LAATodayCalendarPalette.cardBorder(for: bar.event, in: calendars, colorScheme: colorScheme)
                        Button { onSelectEvent(bar.event) } label: {
                            HStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: LAARadius.small)
                                    .fill(accent)
                                    .frame(width: 3, height: max(10, laneH - 8))
                                    .accessibilityHidden(true)
                                if w >= 42 {
                                    Text(verbatim: bar.event.title)
                                        .laaTextStyle(.note)
                                        .fontWeight(.medium)
                                        .foregroundStyle(LAAColor.text)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                            }
                            .padding(.horizontal, w >= 42 ? LAASpace.s4 : 3)
                            .frame(width: w, height: laneH, alignment: .leading)
                            .background {
                                ZStack {
                                    RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous).fill(LAAColor.surface)
                                    RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous).fill(tint)
                                    RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                                        .strokeBorder(border, lineWidth: LAAStroke.rule)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: bar.event.title))
                        .offset(x: x, y: y)
                        .accessibilityIdentifier("laa.calendar.event.\(bar.event.googleID ?? bar.event.id)")
                    }

                    if today, let minutes = LAATodayTimelineLayout.nowMinutes(now: Date(), on: day) {
                        Rectangle()
                            .fill(LAAColor.link)
                            .frame(width: 1.5, height: rowHeight - 8)
                            .offset(x: trackW * CGFloat(minutes / LAATodayTimelineLayout.minutesPerDay), y: 4)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(height: rowHeight)
        }
    }
}

// MARK: - CollectUI Month Grid (`M`)

/// Full-width 6-week hairline calendar matching CollectUI `frame_05` & `frame_06`:
/// circular selected/today indicator, compact tinted event chips with `+N` overflow,
/// and the selected day's schedule directly below.
struct LAATodayMonthCalendarView: View {
    let selectedDate: Date
    let events: [LAACalendarEvent]
    let calendars: [LAAGoogleCalendar]
    let onSelectDate: (Date) -> Void
    let onSelectEvent: (LAACalendarEvent) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.laaDesktop) private var desktop
    @ScaledMetric(relativeTo: .footnote) private var dayNumberSize: CGFloat = 13

    var body: some View {
        let cal = Calendar.current
        let days = LAACalendarMode.monthGridDays(containing: selectedDate, calendar: cal)
        let buckets = LAATodayMonthLayout.eventsByDay(events, days: days, calendar: cal)
        let selectedStart = cal.startOfDay(for: selectedDate)
        let selectedEnd = cal.date(byAdding: .day, value: 1, to: selectedStart) ?? selectedStart
        let selectedEvents = events.filter { $0.overlaps(start: selectedStart, end: selectedEnd) }

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: LAASpace.s24) {
                VStack(spacing: 0) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 0) {
                        ForEach(["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"], id: \.self) { weekday in
                            Text(verbatim: weekday)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, LAASpace.s8)
                        }
                    }
                    ForEach(0..<6, id: \.self) { weekIndex in
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(height: LAAStroke.rule)
                        HStack(alignment: .top, spacing: 2) {
                            ForEach(0..<7, id: \.self) { col in
                                let day = days[weekIndex * 7 + col]
                                let inMonth = cal.isDate(day, equalTo: selectedDate, toGranularity: .month)
                                monthCell(day: day, events: buckets[day] ?? [], inMonth: inMonth, calendar: cal)
                            }
                        }
                        .padding(.vertical, LAASpace.s4)
                    }
                }
                .accessibilityIdentifier("laa.today.month.grid")

                LAATodayAgendaDaySection(date: selectedStart, events: selectedEvents,
                                         calendars: calendars, onSelect: onSelectEvent)
            }
            .padding(.vertical, LAASpace.s8)
        }
        .scrollIndicators(desktop ? .automatic : .hidden)
    }

    private func monthCell(day: Date, events: [LAACalendarEvent], inMonth: Bool, calendar cal: Calendar) -> some View {
        let selected = cal.isDate(day, inSameDayAs: selectedDate)
        let today = cal.isDateInToday(day)
        let shown = Array(events.prefix(2))
        let overflow = max(0, events.count - shown.count)

        return Button { onSelectDate(day) } label: {
            VStack(spacing: 3) {
                Text(verbatim: LAADateText.string(day, .dayNumber))
                    .font(.system(size: dayNumberSize, weight: selected || today ? .semibold : .regular))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(LAACanvas.iphone.label / dayNumberSize)
                    .padding(.horizontal, LAASpace.hair)
                    .foregroundStyle(selected ? LAAColor.filledButtonText
                                     : (today ? LAAColor.link : (inMonth ? LAAColor.text : LAAColor.secondaryText.opacity(0.55))))
                    .frame(minWidth: 24, minHeight: 24)
                    .background {
                        if selected {
                            Circle().fill(LAAColor.filledButton)
                        } else if today {
                            Circle().fill(LAAColor.selectionFill)
                        }
                    }

                ForEach(shown) { event in
                    let tint = LAATodayCalendarPalette.cardTint(for: event, in: calendars, colorScheme: colorScheme)
                    Text(verbatim: event.title)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tint, in: RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous))
                }

                if overflow > 0 {
                    Text(verbatim: "+\(overflow)")
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            // laa-design:allow oversized-button month-grid-cell
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: LAADateText.string(day, .day) + " · \(events.count)件"))
    }
}

// MARK: - CollectUI Year Overview (`Y`)

/// 3×4 grid of 12 compact month cards matching CollectUI `frame_10`:
/// each card renders a crisp Canvas mini-month heatmap highlighting today and loaded events;
/// tapping any month jumps directly into Month view.
struct LAATodayYearOverviewView: View {
    let selectedDate: Date
    let events: [LAACalendarEvent]
    let onSelectMonth: (Date) -> Void

    @Environment(\.laaDesktop) private var desktop

    var body: some View {
        let cal = Calendar.current
        let year = cal.component(.year, from: selectedDate)
        let columns = Array(repeating: GridItem(.flexible(), spacing: LAASpace.s12), count: desktop ? 4 : 3)
        let eventDayKeys = Set(events.map { LAADateText.string($0.start, .dateFile) })

        ScrollView(.vertical) {
            LazyVGrid(columns: columns, spacing: LAASpace.s12) {
                ForEach(1...12, id: \.self) { month in
                    if let monthStart = cal.date(from: DateComponents(year: year, month: month, day: 1)) {
                        monthCard(month: month, monthStart: monthStart, eventDayKeys: eventDayKeys, calendar: cal)
                    }
                }
            }
            .padding(.vertical, LAASpace.s8)
        }
        .scrollIndicators(desktop ? .automatic : .hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.year.grid")
    }

    private func monthCard(month: Int, monthStart: Date, eventDayKeys: Set<String>, calendar cal: Calendar) -> some View {
        let isSelectedMonth = cal.isDate(monthStart, equalTo: selectedDate, toGranularity: .month)
        let isCurrentMonth = cal.isDate(monthStart, equalTo: Date(), toGranularity: .month)
        let daysInMonth = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 30
        let firstWeekday = cal.component(.weekday, from: monthStart) - 1 // 0 = Sun
        let todayDay = isCurrentMonth ? cal.component(.day, from: Date()) : -1
        let monthPrefix = String(format: "%04d-%02d-", cal.component(.year, from: monthStart), month)
        let activeDays = Set((1...daysInMonth).filter { eventDayKeys.contains(monthPrefix + String(format: "%02d", $0)) })

        return Button { onSelectMonth(monthStart) } label: {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                Text(verbatim: "\(month)月")
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .foregroundStyle(isSelectedMonth || isCurrentMonth ? LAAColor.link : LAAColor.text)

                Canvas { context, size in
                    let cols = 7
                    let rows = 6
                    let gap: CGFloat = 2
                    let cellW = (size.width - gap * CGFloat(cols - 1)) / CGFloat(cols)
                    let cellH = (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
                    let side = max(3, min(cellW, cellH))
                    let stepX = (size.width - side * CGFloat(cols)) / CGFloat(cols - 1) + side
                    let stepY = (size.height - side * CGFloat(rows)) / CGFloat(rows - 1) + side

                    for dayNum in 1...daysInMonth {
                        let slot = firstWeekday + (dayNum - 1)
                        let row = slot / 7
                        let col = slot % 7
                        guard row < rows else { continue }
                        let rect = CGRect(x: CGFloat(col) * stepX, y: CGFloat(row) * stepY, width: side, height: side)
                        let shape = Path(roundedRect: rect, cornerSize: CGSize(width: 2, height: 2))
                        let fill: Color
                        if dayNum == todayDay {
                            fill = LAAColor.filledButton
                        } else if activeDays.contains(dayNum) {
                            fill = LAAColor.link.opacity(0.65)
                        } else {
                            fill = LAAColor.separator.opacity(0.55)
                        }
                        context.fill(shape, with: .color(fill))
                    }
                }
                // laa-design:allow oversized-button year-overview-month-card
                .frame(height: 62)
                .accessibilityHidden(true)
            }
            .padding(LAASpace.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous))
            .overlay {
                if isSelectedMonth {
                    RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                        .strokeBorder(LAAColor.link, lineWidth: 1.5)
                }
            }
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: "\(cal.component(.year, from: monthStart))年\(month)月"))
        .accessibilityAddTraits(isSelectedMonth ? .isSelected : [])
        .accessibilityIdentifier("laa.today.year.month.\(month)")
    }
}

// MARK: - CollectUI Agenda List (`☰`)

struct LAATodayAgendaListView: View {
    let days: [Date]
    let events: [LAACalendarEvent]
    let calendars: [LAAGoogleCalendar]
    let onSelectEvent: (LAACalendarEvent) -> Void
    @Environment(\.laaDesktop) private var desktop

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: LAASpace.s24) {
                ForEach(days, id: \.timeIntervalSince1970) { day in
                    let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
                    let matching = events.filter { $0.overlaps(start: day, end: end) }
                    LAATodayAgendaDaySection(date: day, events: matching, calendars: calendars, onSelect: onSelectEvent)
                }
            }
            .padding(.vertical, LAASpace.s8)
        }
        .scrollIndicators(desktop ? .automatic : .hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.agenda")
    }
}

struct LAATodayAgendaDaySection: View {
    let date: Date
    let events: [LAACalendarEvent]
    let calendars: [LAAGoogleCalendar]
    let onSelect: (LAACalendarEvent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            let label = LAADateText.string(date, .day)
            LAASectionHeader(Calendar.current.isDateInToday(date) ? LAACopy.Today.todayBadge + " · " + label : label)
            if events.isEmpty {
                LAAEmptyState(message: LAACopy.Today.noEvents)
            } else {
                LAAListSurface {
                    ForEach(events) { event in
                        if event.id != events.first?.id { LAAListDivider() }
                        let accent = LAATodayCalendarPalette.accent(for: event, in: calendars)
                        LAAListRow(action: { onSelect(event) }) {
                            HStack(alignment: .top, spacing: LAASpace.s12) {
                                RoundedRectangle(cornerRadius: LAARadius.small)
                                    .fill(accent)
                                    .frame(width: 3, height: 22)
                                    .padding(.top, 2)
                                    .accessibilityHidden(true)
                                Text(verbatim: event.allDay ? LAACopy.Today.allDay : LAADateText.string(event.start, .time))
                                    .laaTextStyle(.secondary)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .frame(minWidth: 48, alignment: .leading)
                                VStack(alignment: .leading, spacing: LAASpace.s4) {
                                    Text(verbatim: event.title).laaTextStyle(.rowTitle)
                                    if let location = event.location, !location.isEmpty {
                                        Text(verbatim: location)
                                            .laaTextStyle(.secondary)
                                            .foregroundStyle(LAAColor.secondaryText)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .accessibilityIdentifier("laa.calendar.event.\(event.googleID ?? event.id)")
                    }
                }
            }
        }
    }
}
#endif
