#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - CollectUI Liquid Glass Header Card (Large Date + Today Indicator + 7-Day Week Strip)

/// Single cohesive Liquid Glass calendar surface anchored at the top of Today › 予定:
/// large date heading, unmistakable Today indicator / jump button, period steppers,
/// and the 7-day rounded-squircle Week Strip with event dots.
struct LAATodayCalendarHeaderCard: View {
    static let weekSwipeMinimumDistance: CGFloat = 32
    static let weekSwipeThreshold: CGFloat = 36
    static let weekSwipeAxisDominance: CGFloat = 1.25
    static let weekSwipeMaxVisualOffset: CGFloat = 28
    static let weekSwipeDampingFactor: CGFloat = 0.28

    @ObservedObject var calendar: LAATodayCalendar
    let onMovePeriod: (Int) -> Void
    let onJumpToday: () -> Void
    let onSelectDate: (Date) -> Void

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ScaledMetric(relativeTo: .title2) private var largeDateSize: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var stripNumberSize: CGFloat = 16
    @Namespace private var dayHighlight
    @State private var hoveredWeekDay: Date?
    @State private var periodStepFeedback = 0
    @State private var weekSwipeOffset: CGFloat = 0
    @State private var weekSwipeDirection = 0
    @ScaledMetric(relativeTo: .footnote) private var capHeight: CGFloat = 24
    /// Set once the tile has moved; until then, and after the strip was away, it simply stands on the
    /// selected day.
    @State private var tileLeading: CGFloat?
    @State private var tileTrailing: CGFloat?
    @GestureState private var weekDragging = false

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    /// Resolves a horizontal week-strip drag into `+1` (next period), `-1` (previous period), or `nil`.
    static func swipeStep(for translation: CGSize) -> Int? {
        guard abs(translation.width) > abs(translation.height) * weekSwipeAxisDominance else { return nil }
        if translation.width < -weekSwipeThreshold { return 1 }
        if translation.width > weekSwipeThreshold { return -1 }
        return nil
    }

    /// Damped live horizontal offset while dragging the week strip (`0` under Reduce Motion).
    static func weekSwipeVisualOffset(for translation: CGSize, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion,
              abs(translation.width) > abs(translation.height) * weekSwipeAxisDominance else { return 0 }
        return min(weekSwipeMaxVisualOffset, max(-weekSwipeMaxVisualOffset, translation.width * weekSwipeDampingFactor))
    }

    private var weekDays: [Date] {
        LAACalendarMode.weekDays(containing: calendar.selectedDate)
    }

    private var showsWeekStrip: Bool {
        calendar.mode == .day || calendar.mode == .list
    }

    /// On iPhone the week is the upper of the day's two sheets, not a card lying on one: a box around
    /// it would leave a seam where the sheets are meant to become a single page.
    private var isSheet: Bool { showsWeekStrip && !desktop }

    private var isViewingToday: Bool {
        calendar.isViewingToday()
    }

    private var primaryDateTitle: String {
        LAATodayMonthAccessibility.headerPrimaryTitle(
            mode: calendar.mode,
            selectedDate: calendar.selectedDate,
            weekDays: weekDays,
            language: appLanguage.selection
        )
    }

    private var secondaryDateSubtitle: String? {
        LAATodayMonthAccessibility.headerSecondarySubtitle(
            mode: calendar.mode,
            selectedDate: calendar.selectedDate,
            language: appLanguage.selection
        )
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            headerRow
            if showsWeekStrip {
                weekStrip
            }
        }
        .padding(.horizontal, isSheet ? 0 : LAASpace.s16)
        .padding(.top, isSheet ? LAASpace.s4 : LAASpace.s12)
        .padding(.bottom, isSheet ? 0 : LAASpace.s12)
        // Plain editorial surface + hairline rule ("Glass on the controls, plain panels"):
        // keeps Today › Schedule within DESIGN.md's <=3 glass clusters and avoids glass-on-glass.
        .background(cardShape.fill(LAAColor.surface).opacity(isSheet ? 0 : 1))
        .overlay {
            cardShape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                .opacity(isSheet ? 0 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.calendar.header")
    }

    private var todayBadgeTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity)
    }

    private var weekStripTransition: AnyTransition {
        guard !reduceMotion, weekSwipeDirection != 0 else { return .opacity }
        let forward = weekSwipeDirection > 0
        return .asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
        )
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

            // On iPhone the same status and return action live at thumb height.
            if desktop { todayIndicatorSlot }

            LAAGlassButtonGroup {
                LAAChromeIconButton(icon: .back, label: AppLocalization.string("Previous", language: appLanguage.selection),
                                    identifier: "laa.today.calendar.previous",
                                    tint: LAAColor.text, onGlass: true) {
                    stepPeriod(-1)
                }
                LAAGlassGroupDivider()
                LAAChromeIconButton(systemName: "chevron.right", label: AppLocalization.string("Next", language: appLanguage.selection),
                                    identifier: "laa.today.calendar.next",
                                    tint: LAAColor.text, onGlass: true) {
                    stepPeriod(1)
                }
            }
            .fixedSize()
            .sensoryFeedback(.selection, trigger: periodStepFeedback) { _, _ in !showsWeekStrip }
        }
    }

    private var todayIndicatorSlot: some View {
        let hitHeight = desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
        let badgeShape = RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
        return ZStack(alignment: .trailing) {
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
                .background {
                    if reduceMotion {
                        badgeShape.fill(LAAColor.selectionFill)
                    } else {
                        badgeShape
                            .fill(LAAColor.selectionFill)
                            .matchedGeometryEffect(id: "today.header.badge", in: dayHighlight)
                    }
                }
                .frame(minHeight: hitHeight)
                .fixedSize()
                .transition(todayBadgeTransition)
                .accessibilityIdentifier("laa.today.indicator.today")
            } else {
                Button {
                    triggerJumpToday()
                } label: {
                    Text(verbatim: LAACopy.Today.todayBadge)
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.filledButtonText)
                        .padding(.horizontal, LAASpace.s12)
                        .padding(.vertical, LAASpace.s4)
                        .background {
                            if reduceMotion {
                                badgeShape.fill(LAAColor.filledButton)
                            } else {
                                badgeShape
                                    .fill(LAAColor.filledButton)
                                    .matchedGeometryEffect(id: "today.header.badge", in: dayHighlight)
                            }
                        }
                        .frame(minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LAATactilePressButtonStyle())
                .fixedSize()
                .transition(todayBadgeTransition)
                .accessibilityLabel(Text(verbatim: LAACopy.Today.jumpToToday))
                .accessibilityIdentifier("laa.today.header.jumpToday")
            }
        }
        .fixedSize()
        // The badge and the jump button are one control changing its face: the press spring.
        .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: isViewingToday)
    }

    private func stepPeriod(_ direction: Int) {
        weekSwipeDirection = direction >= 0 ? 1 : -1
        periodStepFeedback &+= 1
        LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) {
            onMovePeriod(direction)
        }
    }

    private func triggerJumpToday() {
        weekSwipeDirection = 0
        periodStepFeedback &+= 1
        LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) {
            onJumpToday()
        }
    }

    private var weekStrip: some View {
        let cal = Calendar.current
        let days = weekDays
        let weekID = days.first.map { LAADateText.string($0, .dateFile) } ?? ""
        let selectedDayID = LAADateText.string(calendar.selectedDate, .dateFile)
        let eventDays = daysWithEvents(in: days, calendar: cal)
        let column = CGFloat(days.firstIndex { cal.isDate($0, inSameDayAs: calendar.selectedDate) } ?? 0)
        let leaf = LAATodayDayTileShape(part: .leaf, leading: tileLeading ?? column, trailing: tileTrailing ?? column, capHeight: capHeight)
        let cap = LAATodayDayTileShape(part: .cap, leading: tileLeading ?? column, trailing: tileTrailing ?? column, capHeight: capHeight)
        // The cells set the height; the tile only lies under and over them.
        return ZStack {
            HStack(spacing: LAASpace.s4) {
                ForEach(days, id: \.timeIntervalSince1970) { day in
                    let selected = cal.isDate(day, inSameDayAs: calendar.selectedDate)
                    let today = cal.isDateInToday(day)
                    weekStripCell(day: day, selected: selected, today: today, hasEvents: eventDays.contains(day))
                }
            }
            .id(weekID)
            .transition(weekStripTransition)
            .offset(x: reduceMotion ? 0 : weekSwipeOffset)
        }
        .background {
            ZStack {
                leaf.fill(LAAColor.surface)
                leaf.stroke(LAAColor.separator, lineWidth: LAAStroke.rule)
            }
            .transaction(tileStill)
        }
        .overlay {
            // The cap passes over the weekdays and turns only what it covers.
            ZStack {
                cap.fill(LAAColor.filledButton).transaction(tileStill)
                weekdayLabels(days)
                    .id(weekID)
                    .transition(weekStripTransition)
                    .offset(x: reduceMotion ? 0 : weekSwipeOffset)
                    .mask { cap.transaction(tileStill) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(.vertical, LAAStroke.rule)
        .onChange(of: column) { from, to in moveTile(from: from, to: to) }
        .onDisappear { (tileLeading, tileTrailing) = (nil, nil) }
        .clipped()
        // The week spring (LAAInteractionMotion.week). Under Reduce Motion nothing here travels: the
        // highlight has no matched geometry, a new week only fades and the swipe offset stays 0, so
        // the change cross-fades in place.
        .animation(LAAGlassMotion.crossFade(.week, reduceMotion: reduceMotion), value: selectedDayID)
        .animation(LAAGlassMotion.crossFade(.week, reduceMotion: reduceMotion), value: weekID)
        .laaSwipeNavigationExcluded()
        .gesture(
            DragGesture(minimumDistance: Self.weekSwipeMinimumDistance, coordinateSpace: .local)
                .updating($weekDragging) { _, dragging, _ in dragging = true }
                .onChanged { value in
                    let offset = Self.weekSwipeVisualOffset(for: value.translation, reduceMotion: reduceMotion)
                    if offset != weekSwipeOffset {
                        if let animation = LAAGlassMotion.follow(reduceMotion: reduceMotion) {
                            withAnimation(animation) { weekSwipeOffset = offset }
                        } else {
                            weekSwipeOffset = offset
                        }
                    }
                }
                .onEnded { value in
                    if let direction = Self.swipeStep(for: value.translation) {
                        weekSwipeOffset = 0
                        stepPeriod(direction)
                    } else if weekSwipeOffset != 0 {
                        LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) {
                            weekSwipeOffset = 0
                        }
                    }
                }
        )
        .onChange(of: weekDragging) { _, dragging in
            guard !dragging, weekSwipeOffset != 0 else { return }
            Task { @MainActor in
                if !weekDragging, weekSwipeOffset != 0 {
                    LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) {
                        weekSwipeOffset = 0
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: calendar.selectedDate)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.weekstrip")
    }

    private func weekdayLabel(_ day: Date, color: Color, strong: Bool) -> some View {
        Text(verbatim: LAATodayMonthAccessibility.weekdayShortTitle(day, language: appLanguage.selection))
            .laaTextStyle(.note)
            .fontWeight(strong ? .semibold : .regular)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .frame(height: capHeight)
    }

    private func weekdayLabels(_ days: [Date]) -> some View {
        HStack(spacing: LAASpace.s4) {
            ForEach(days, id: \.timeIntervalSince1970) { day in
                weekdayLabel(day, color: LAAColor.filledButtonText, strong: true)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Under Reduce Motion the tile changes place at once; only what is written on it cross-fades.
    private func tileStill(_ transaction: inout Transaction) {
        if reduceMotion { transaction.animation = nil }
    }

    /// The side facing the new day leaves first; the other follows on the softer spring.
    private func moveTile(from: CGFloat, to: CGFloat) {
        guard !reduceMotion else {
            (tileLeading, tileTrailing) = (to, to)
            return
        }
        if tileLeading == nil { (tileLeading, tileTrailing) = (from, from) }
        withAnimation(LAAGlassMotion.spring(to < from ? .snappy : .soft, reduceMotion: reduceMotion)) { tileLeading = to }
        withAnimation(LAAGlassMotion.spring(to < from ? .soft : .snappy, reduceMotion: reduceMotion)) { tileTrailing = to }
    }

    private func weekStripCell(day: Date, selected: Bool, today: Bool, hasEvents: Bool) -> some View {
        let dayID = LAADateText.string(day, .dateFile)
        let isHovered = desktop && !selected && (hoveredWeekDay.map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false)
        let cellShape = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        return Button {
            LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) {
                onSelectDate(day)
            }
        } label: {
            VStack(spacing: 0) {
                weekdayLabel(day, color: today ? LAAColor.link : LAAColor.secondaryText, strong: today)
                VStack(spacing: 3) {
                    Text(verbatim: LAADateText.string(day, .dayNumber))
                        .font(.system(size: desktop ? stripNumberSize * LAAType.platformScale : stripNumberSize,
                                      weight: selected || today ? .semibold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(today ? LAAColor.link : LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Circle()
                        .fill(hasEvents ? LAAColor.link : Color.clear)
                        .frame(width: 4, height: 4)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, LAASpace.s8)
            }
            .frame(maxWidth: .infinity)
            .background {
                if isHovered { cellShape.fill(LAAColor.selectionFill.opacity(LAAOpacity.hover)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .onHover { inside in
            guard desktop else { return }
            if inside {
                hoveredWeekDay = day
            } else if hoveredWeekDay.map({ Calendar.current.isDate($0, inSameDayAs: day) }) == true {
                hoveredWeekDay = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: today
            ? LAATodayMonthAccessibility.todayDayLabel(day, language: appLanguage.selection)
            : LAATodayMonthAccessibility.dayDateLabel(day, language: appLanguage.selection)))
        .accessibilityIdentifier("laa.today.weekstrip.day.\(dayID)")
    }

    private func daysWithEvents(in days: [Date], calendar cal: Calendar) -> Set<Date> {
        guard !days.isEmpty, !calendar.events.isEmpty else { return [] }
        let spans: [(day: Date, end: Date)] = days.compactMap { day in
            guard let end = cal.date(byAdding: .day, value: 1, to: day) else { return nil }
            return (day, end)
        }
        guard let firstStart = spans.first?.day, let lastEnd = spans.last?.end else { return [] }
        var matched = Set<Date>()
        for event in calendar.events {
            guard event.overlaps(start: firstStart, end: lastEnd) else { continue }
            for span in spans where !matched.contains(span.day) && event.overlaps(start: span.day, end: span.end) {
                matched.insert(span.day)
            }
            if matched.count == spans.count { break }
        }
        return matched
    }
}

// MARK: - CollectUI Floating Liquid Glass Calendar Mode Dock

/// The phone keeps the period rail stationary between two actions. Changing the
/// date turns the Today status into a return button, never moving a thumb target.
/// Catalyst retains its two-way layout switch and contextual jump.
struct LAATodayCalendarModeDock: View {
    enum DockGlassSlot: String, CaseIterable, Sendable {
        case agenda = "dock.agenda"
        case period = "dock.period"
        case today = "dock.today"
    }

    static let periodSlotSpacing: CGFloat = 2
    private static let periodTrackSpace = "laa.calendar.mode.periodTrack"

    /// Morph identity passed into `.laaInteractiveGlass(in:interactive:tinted:glassID:namespace:)`
    /// (which attaches native iOS 26+ `.glassEffectID` and `.glassEffectTransition`).
    static func glassEffectID(for slot: DockGlassSlot) -> String {
        slot.rawValue
    }

    /// Maps a local X position inside the `[D | W | M | Y]` track to its segment index.
    static func periodSlotIndex(
        atX x: CGFloat,
        slotWidth: CGFloat,
        spacing: CGFloat = periodSlotSpacing,
        inset: CGFloat = LAASpace.s4,
        count: Int = LAACalendarMode.calendarModes.count
    ) -> Int {
        let step = slotWidth + spacing
        let effectiveInset = inset - spacing / 2
        return LAAGlassTravelingLens.index(atX: x, count: count, itemWidth: step, inset: effectiveInset)
    }

    /// Computes the rubber-banded horizontal center of the selection lens.
    static func periodLensCenterX(
        atX x: CGFloat,
        slotWidth: CGFloat,
        spacing: CGFloat = periodSlotSpacing,
        inset: CGFloat = LAASpace.s4,
        count: Int = LAACalendarMode.calendarModes.count
    ) -> CGFloat {
        let step = slotWidth + spacing
        let effectiveInset = inset - spacing / 2
        return LAAGlassTravelingLens.clampedCenterX(x, count: count, itemWidth: step, inset: effectiveInset)
    }

    /// Width inside the screen margins. The narrowest phone offers 288 pt:
    /// six 44 pt targets, two 8 pt gaps and 4 pt inside each end of the rail.
    struct PhoneLayout {
        let slot: CGFloat
        let today: CGFloat

        init(available: CGFloat) {
            let hit = LAAControl.IPhone.hitArea
            let controls = available - hit - 2 * LAASpace.s8 - 2 * LAASpace.s4
            today = min(hit + LAASpace.s24, max(hit, controls - 4 * hit))
            slot = min(hit + LAASpace.s12, max(hit, (controls - today) / 4))
        }
    }

    /// A vertical scroll or a lift outside the rail cancels rather than choosing
    /// the first/last period. Small thumb drift just beyond the ends is fine.
    static func scrubX(location: CGPoint, translation: CGSize, size: CGSize, rtl: Bool) -> CGFloat? {
        let slop = CGFloat(LAASpace.s12)
        guard abs(translation.width) > abs(translation.height),
              CGRect(origin: .zero, size: size).insetBy(dx: -slop, dy: -slop).contains(location) else { return nil }
        return rtl ? size.width - location.x : location.x
    }

    @ObservedObject var calendar: LAATodayCalendar
    let onSelectMode: (LAACalendarMode) -> Void
    let onToggleAgenda: () -> Void
    let onJumpToday: () -> Void
    var availableWidth: CGFloat = 0

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Namespace private var modeHighlight
    @Namespace private var dockGlass

    @Environment(\.layoutDirection) private var layoutDirection
    @ScaledMetric(relativeTo: .footnote) private var scaledLineHeight = 18.0
    @State private var todayJumpFeedback = 0
    @GestureState private var periodDragX: CGFloat?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var phone: PhoneLayout { PhoneLayout(available: availableWidth) }
    private var capsuleHeight: CGFloat {
        desktop ? 32 * LAAType.platformScale : max(LAATodayLayoutMetrics.modeDockVisualHeight, scaledLineHeight + LAASpace.s8)
    }

    private var hitHeight: CGFloat {
        desktop ? LAAControl.Mac.hitArea * LAAType.platformScale : max(LAATodayLayoutMetrics.modeDockHeight, capsuleHeight)
    }

    private var periodSlotWidth: CGFloat {
        desktop ? 30 * LAAType.platformScale : phone.slot
    }

    var body: some View {
        let isViewingToday = calendar.isViewingToday()
        LAAGlassClusterScope(spacing: LAASpace.s8) {
            HStack(spacing: LAASpace.s8) {
                if desktop { agendaToggleCapsule } else { phoneLayoutAction }
                periodModeCapsule
                if !desktop {
                    phoneToday(current: isViewingToday)
                } else if !isViewingToday {
                    todayJumpCapsule
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: isViewingToday)
        }
        .sensoryFeedback(.selection, trigger: calendar.mode)
        // The Today button disappears on activation. Keep feedback on the dock;
        // the week strip already handles date feedback in Day and Agenda.
        .sensoryFeedback(.selection, trigger: todayJumpFeedback) { _, _ in
            calendar.mode != .day && calendar.mode != .list
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.calendar.dock")
    }

    private var phoneLayoutAction: some View {
        let inAgenda = calendar.mode == .list
        let title = inAgenda ? "Calendar" : LAACalendarMode.list.title
        return Button {
            animate { onToggleAgenda() }
        } label: {
            LAAChromeIconSurface(icon: inAgenda ? .calendar : .menu,
                                 interactive: !reduceMotion,
                                 glassID: Self.glassEffectID(for: .agenda), namespace: dockGlass)
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: calendar.mode.title))
        .accessibilityHint(Text(verbatim: inAgenda ? "Return to \(calendar.lastCalendarMode.title)" : ""))
        .accessibilityIdentifier(inAgenda ? "laa.calendar.mode.calendar" : "laa.calendar.mode.list")
        .accessibilityShowsLargeContentViewer { Text(verbatim: title) }
    }

    @ViewBuilder private func phoneToday(current: Bool) -> some View {
        let title = LAACopy.Today.jumpToToday
        let label = ViewThatFits(in: .horizontal) {
            Text(verbatim: title)
                .laaTextStyle(.secondary)
                .fontWeight(.semibold)
                .fixedSize()
                .padding(.horizontal, LAASpace.s4)
            LAAIconImage(.today, size: LAAIconSize.row, selected: !current)
        }
        .frame(width: phone.today, height: capsuleHeight)
        if current {
            label.foregroundStyle(LAAColor.secondaryText)
                // laa-design:allow pill Today status occupies the same space as the return action.
                .laaInteractiveGlass(in: Capsule(), interactive: false,
                                     glassID: Self.glassEffectID(for: .today), namespace: dockGlass)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityIdentifier("laa.today.indicator.today")
        } else {
            Button {
                todayJumpFeedback &+= 1
                animate { onJumpToday() }
            } label: {
                label.foregroundStyle(LAAColor.filledButtonText)
                    // laa-design:allow pill Same return treatment as the calendar header, at thumb height.
                    .background(LAAColor.filledButton, in: Capsule())
                    .frame(minHeight: hitHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LAATactilePressButtonStyle())
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityIdentifier("laa.calendar.mode.today")
            .accessibilityShowsLargeContentViewer { Text(verbatim: title) }
        }
    }

    private var agendaToggleCapsule: some View {
        let isList = calendar.mode == .list
        return HStack(spacing: Self.periodSlotSpacing) {
            dockIconToggle(icon: .menu, label: "Agenda", identifier: "laa.calendar.mode.list", active: isList) {
                if !isList { animate { onSelectMode(.list) } }
            }
            dockIconToggle(icon: .calendar, label: "Calendar", identifier: "laa.calendar.mode.calendar", active: !isList) {
                if isList { animate { onToggleAgenda() } }
            }
        }
        .animation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion), value: isList)
        .padding(.horizontal, LAASpace.s4)
        .frame(height: capsuleHeight)
        .laaInteractiveGlass(
            // laa-design:allow pill Interactive Liquid Glass Agenda/Calendar toggle capsule follows OS glass capsule geometry.
            in: Capsule(),
            interactive: true,
            glassID: Self.glassEffectID(for: .agenda),
            namespace: dockGlass
        )
    }

    private func dockIconToggle(icon: LAAIcon, label: String, identifier: String,
                                active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LAAIconImage(icon, size: desktop ? LAAIconSize.inline * LAAType.platformScale : LAAIconSize.row,
                         selected: active)
                .foregroundStyle(active ? LAAColor.link : LAAColor.secondaryText)
                .frame(width: periodSlotWidth,
                       height: capsuleHeight - LAASpace.s8)
                .background {
                    if active {
                        LAAGlassTravelingLens(id: "calendar.agenda.pill", in: modeHighlight)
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
        let modes = LAACalendarMode.calendarModes
        let slotWidth = periodSlotWidth
        let pillHeight = capsuleHeight - LAASpace.s8
        let active = periodDragX.map { Self.periodSlotIndex(atX: $0, slotWidth: slotWidth, spacing: 0) }
            ?? modes.firstIndex(of: calendar.mode)
        return HStack(spacing: desktop ? Self.periodSlotSpacing : 0) {
            ForEach(Array(modes.enumerated()), id: \.element.id) { index, mode in
                let selected = calendar.mode == mode
                let lit = active == index
                Button {
                    if !selected { animate { onSelectMode(mode) } }
                } label: {
                    ViewThatFits(in: .horizontal) {
                        if lit && !desktop {
                            Text(verbatim: mode.title).fixedSize().padding(.horizontal, LAASpace.s4)
                        }
                        Text(verbatim: mode.shortLabel)
                    }
                    .laaTextStyle(.secondary)
                    .fontWeight(lit ? .semibold : .medium)
                    .foregroundStyle(lit ? LAAColor.link : LAAColor.text)
                    .frame(width: slotWidth, height: pillHeight)
                    .background {
                        if desktop && selected {
                            LAAGlassTravelingLens(id: "calendar.mode.pill", in: modeHighlight)
                        }
                    }
                    .frame(minHeight: hitHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: mode.title))
                .accessibilityInputLabels([Text(verbatim: mode.title), Text(verbatim: mode.shortLabel)])
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("laa.calendar.mode." + mode.rawValue)
                .accessibilityShowsLargeContentViewer { Text(verbatim: mode.title) }
            }
        }
        .padding(.horizontal, LAASpace.s4)
        .frame(height: capsuleHeight)
        .background(alignment: .leading) {
            if !desktop, let active {
                // Keep a single lens alive across tap, scrub, release and cancellation.
                // Reduced motion previews discrete slots without following the finger.
                let resting = LAAGlassTravelingLens.centerX(ofIndex: active, itemWidth: slotWidth)
                let x = reduceMotion ? resting : periodDragX.map {
                    Self.periodLensCenterX(atX: $0, slotWidth: slotWidth, spacing: 0)
                } ?? resting
                LAAGlassTravelingLens()
                    .frame(width: slotWidth, height: pillHeight)
                    .offset(x: (layoutDirection == .rightToLeft ? -1 : 1) * (x - slotWidth / 2))
                    .animation(periodDragX == nil ? LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)
                               : LAAGlassMotion.follow(reduceMotion: reduceMotion), value: x)
            }
        }
        .laaInteractiveGlass(
            // laa-design:allow pill Interactive Liquid Glass D/W/M/Y period capsule follows OS glass capsule geometry.
            in: Capsule(),
            interactive: !reduceMotion,
            glassID: Self.glassEffectID(for: .period),
            namespace: dockGlass
        )
        .frame(minHeight: hitHeight)
        .coordinateSpace(.named(Self.periodTrackSpace))
        .laaSwipeNavigationExcluded()
        .highPriorityGesture(periodSlideGesture(modes: modes, slotWidth: slotWidth), including: desktop ? .subviews : .all)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.calendar.mode")
    }

    private func periodSlideGesture(modes: [LAACalendarMode], slotWidth: CGFloat) -> some Gesture {
        let size = CGSize(width: CGFloat(modes.count) * slotWidth + 2 * LAASpace.s4, height: hitHeight)
        let rtl = layoutDirection == .rightToLeft
        func position(_ value: DragGesture.Value) -> CGFloat? {
            Self.scrubX(location: value.location, translation: value.translation, size: size, rtl: rtl)
        }
        // The drag wins only after recognition. A simple tap remains a real
        // Button action; interruption resets GestureState without a deferred tap.
        return DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.periodTrackSpace))
            .updating($periodDragX) { value, x, _ in x = position(value) }
            .onEnded { value in
                guard let x = position(value) else { return }
                let index = Self.periodSlotIndex(atX: x, slotWidth: slotWidth, spacing: 0, count: modes.count)
                if modes.indices.contains(index), modes[index] != calendar.mode {
                    animate { onSelectMode(modes[index]) }
                }
            }
    }

    private var todayJumpCapsule: some View {
        Button {
            todayJumpFeedback &+= 1
            animate { onJumpToday() }
        } label: {
            Text(verbatim: LAACopy.Today.jumpToToday)
                .laaTextStyle(.secondary)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.link)
                .padding(.horizontal, LAASpace.s16)
                .frame(height: capsuleHeight)
                .laaInteractiveGlass(
                    // laa-design:allow pill Contextual Today jump droplet follows OS tinted Liquid Glass capsule geometry.
                    in: Capsule(),
                    interactive: true,
                    tinted: true,
                    glassID: Self.glassEffectID(for: .today),
                    namespace: dockGlass
                )
                .frame(minHeight: hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: LAACopy.Today.jumpToToday))
        .accessibilityIdentifier("laa.calendar.mode.today")
    }

    private func animate(_ work: () -> Void) {
        if desktop {
            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion, work)
        } else {
            withAnimation(reduceMotion ? nil : .easeOut(duration: LAAMotionToken.quick), work)
        }
    }
}

// MARK: - Day Timeline (`D`) — SPEC.md sections C & D

/// Shared geometry metrics for Schedule D and Routine D on iPhone and Mac Catalyst.
struct LAATodayTimelineMetrics {
    let desktop: Bool
    let platformScale: CGFloat
    let maxColumns: Int
    let gutterWidth: CGFloat
    let gutterGap: CGFloat
    let columnGap: CGFloat
    let rowGap: CGFloat
    let blockVerticalInset: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    let basePointsPerHour: CGFloat
    let minBlockWidth: CGFloat
    let minBlockHeight: CGFloat
    let wordMinWidth: CGFloat
    let twoLineMinHeight: CGFloat
    let nowHideDistance: CGFloat
    let leftBarWidth: CGFloat
    let railWidth: CGFloat
    let railLeftOffset: CGFloat
    let nowDotSize: CGFloat
    let nowStubWidth: CGFloat
    let checkCircleSize: CGFloat
    let checkTrailingInset: CGFloat
    let checkTopInset: CGFloat
    let checkReservedWidth: CGFloat

    init(desktop: Bool, scaledMinBlockHeight: CGFloat) {
        let scale: CGFloat = desktop ? LAAType.platformScale : 1
        self.desktop = desktop
        self.platformScale = scale
        self.maxColumns = desktop ? 3 : 2
        self.gutterWidth = (desktop ? 48 : 40) * scale
        self.gutterGap = LAASpace.s8 * scale
        self.columnGap = LAASpace.s4 * scale
        self.rowGap = LAASpace.s4 * scale
        self.blockVerticalInset = 1 * scale
        self.topInset = LAASpace.s12 * scale
        self.bottomInset = LAASpace.s12 * scale
        self.basePointsPerHour = 64 * scale
        self.minBlockWidth = 150 * scale
        self.minBlockHeight = max(CGFloat(LAATodayOverlapPacking.defaultMinBlockHeight), scaledMinBlockHeight) * scale
        self.wordMinWidth = 220 * scale
        self.twoLineMinHeight = 62 * scale
        self.nowHideDistance = 12 * scale
        self.leftBarWidth = 3 * scale
        self.railWidth = 4 * scale
        self.railLeftOffset = 6 * scale
        self.nowDotSize = LAAComponentToken.Meter.dot * scale
        self.nowStubWidth = 8 * scale
        self.checkCircleSize = 18 * scale
        self.checkTrailingInset = LAASpace.s8 * scale
        self.checkTopInset = LAASpace.s12 * scale
        self.checkReservedWidth = 34 * scale
    }

    var canvasOriginX: CGFloat { gutterWidth + gutterGap }

    func canvasWidth(for containerWidth: CGFloat) -> CGFloat {
        let fallback: CGFloat = desktop ? 600 * platformScale : 392
        let width = containerWidth > 0 ? containerWidth : fallback
        return max(minBlockWidth, width - canvasOriginX)
    }

    static func compactDateTitle(_ date: Date) -> String {
        compactDateFormatter.string(from: date)
    }

    static func compactWeekdayTitle(_ date: Date, language: AppLanguage = AppLanguage.current,
                                    timeZone: TimeZone = .autoupdatingCurrent) -> String {
        LAATodayMonthAccessibility.weekdayShortTitle(date, language: language, timeZone: timeZone)
    }

    private static let compactDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "MM/dd"
        return f
    }()
}

/// Visual state of a timeline block (SPEC.md section C).
enum LAATodayTimelineBlockState: Equatable {
    case normal
    case current
    case done
    case past
    case draft
    case paused
}

/// Flow layout wrapping All Day events across multiple rows without horizontal scrolling (SPEC.md section C).
struct LAATodayFlowWrapLayout: Layout {
    var horizontalSpacing: CGFloat = LAASpace.s16
    var verticalSpacing: CGFloat = LAASpace.s8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + horizontalSpacing + size.width > maxWidth {
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            if x > 0 { x += horizontalSpacing }
            x += size.width
            rowHeight = max(rowHeight, size.height)
            maxRowWidth = max(maxRowWidth, x)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : maxRowWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + horizontalSpacing + size.width > bounds.maxX {
                y += rowHeight + verticalSpacing
                x = bounds.minX
                rowHeight = 0
            }
            if x > bounds.minX { x += horizontalSpacing }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Lays out a block's meta row per SPEC.md section C:
/// category/calendar name first (never dropped, truncates only past 50% of the row),
/// then 4pt gap + tabular time range (truncates first), then optional state word when block >= 220pt.
struct LAATimelineMetaRowLayout: Layout {
    var spacing: CGFloat = LAASpace.s4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = measure(maxWidth: maxWidth, subviews: subviews)
        let totalWidth = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: maxWidth.isFinite ? min(maxWidth, totalWidth) : totalWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(maxWidth: bounds.width, subviews: subviews)
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let size = sizes[index]
            let y = bounds.minY + (bounds.height - size.height) / 2
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
        }
    }

    private func measure(maxWidth: CGFloat, subviews: Subviews) -> [CGSize] {
        guard !subviews.isEmpty else { return [] }
        if !maxWidth.isFinite {
            return subviews.map { $0.sizeThatFits(.unspecified) }
        }
        let gapTotal = spacing * CGFloat(max(0, subviews.count - 1))
        let available = max(0, maxWidth - gapTotal)
        var result = Array(repeating: CGSize.zero, count: subviews.count)

        // Subview 0 is the category/calendar name: keep natural width up to 50% of the row.
        let nameIdeal = subviews[0].sizeThatFits(.unspecified)
        let nameCap = subviews.count > 1 ? max(0, available * 0.5) : available
        let nameWidth = min(nameIdeal.width, nameCap)
        result[0] = subviews[0].sizeThatFits(ProposedViewSize(width: nameWidth, height: nil))

        var remaining = max(0, available - result[0].width)
        if subviews.count >= 3 {
            // Optional trailing state word (Draft / Paused): measure before time so it fits cleanly when enabled.
            let wordIdeal = subviews[2].sizeThatFits(.unspecified)
            let wordWidth = min(wordIdeal.width, max(0, remaining * 0.35))
            result[2] = subviews[2].sizeThatFits(ProposedViewSize(width: wordWidth, height: nil))
            remaining = max(0, remaining - result[2].width)
        }
        if subviews.count >= 2 {
            // Time range receives the remaining width and truncates first if tight.
            let timeIdeal = subviews[1].sizeThatFits(.unspecified)
            let timeWidth = min(timeIdeal.width, remaining)
            result[1] = subviews[1].sizeThatFits(ProposedViewSize(width: timeWidth, height: nil))
        }
        return result
    }
}

/// Invisible hour-height anchors matching `scale` so `ScrollViewReader.scrollTo` lands on the true stretched Y.
/// Each anchor starts `topInset` above its hour rule: the gutter label is centred on the rule, so an anchor
/// at the rule itself put the label's top half above the clip edge (Iris P2: `05:00` sliced under All Day).
struct LAATodayTimelineScrollAnchors: View {
    let scale: LAATodayTimelineScale
    let prefix: String

    /// Y (in canvas coordinates) where `scrollTo(prefix + hour, anchor: .top)` puts the viewport's top edge.
    static func anchorTop(hour: Int, scale: LAATodayTimelineScale) -> Double {
        max(0, scale.y(for: Double(hour * 60)) - scale.topInset)
    }

    var body: some View {
        VStack(spacing: 0) {
            let first = Self.anchorTop(hour: 0, scale: scale)
            Color.clear.frame(height: max(0, CGFloat(first)))
            ForEach(0..<24, id: \.self) { hour in
                let y0 = Self.anchorTop(hour: hour, scale: scale)
                let y1 = Self.anchorTop(hour: hour + 1, scale: scale)
                Color.clear
                    .frame(height: max(0, CGFloat(y1 - y0)))
                    .id("\(prefix)\(hour)")
            }
            let used = Self.anchorTop(hour: 24, scale: scale)
            Color.clear.frame(height: max(0, CGFloat(scale.totalHeight - used)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Draws hour rules, gutter labels, wrapped edge labels, stretched-segment rails, and the under-block Now line.
struct LAATodayTimelineAxisLayer: View {
    let scale: LAATodayTimelineScale
    let metrics: LAATodayTimelineMetrics
    let canvasWidth: CGFloat
    let nowMinutes: Double?

    var body: some View {
        let ticks = scale.gutterTickMinutes()
        let nowY = nowMinutes.map { CGFloat(scale.y(for: $0)) }
        let nowInWrapped = nowMinutes.map { scale.isInsideWrappedSegment($0) } ?? false

        ZStack(alignment: .topLeading) {
            // Solid 1pt hour rules & stretched-segment brackets (`[`).
            Canvas { context, size in
                let x0 = metrics.canvasOriginX
                let rightX = x0 + canvasWidth

                for tick in ticks where Int(tick.rounded()) % 60 == 0 {
                    let y = CGFloat(scale.y(for: tick))
                    var line = Path()
                    line.move(to: CGPoint(x: x0, y: y))
                    line.addLine(to: CGPoint(x: rightX, y: y))
                    context.stroke(line, with: .color(LAAColor.separator), lineWidth: LAAStroke.rule)
                }

                // Open-right bracket in the 8pt gap next to stretched or wrapped spans.
                let railX = x0 - metrics.railLeftOffset
                let railRight = railX + metrics.railWidth
                let capInset = metrics.blockVerticalInset
                for rail in scale.rails {
                    let y0 = CGFloat(rail.yStart) + capInset
                    let y1 = CGFloat(rail.yEnd) - capInset
                    guard y1 > y0 else { continue }
                    var bracket = Path()
                    bracket.move(to: CGPoint(x: railRight, y: y0))
                    bracket.addLine(to: CGPoint(x: railX, y: y0))
                    bracket.addLine(to: CGPoint(x: railX, y: y1))
                    bracket.addLine(to: CGPoint(x: railRight, y: y1))
                    context.stroke(bracket, with: .color(LAAColor.secondaryText), lineWidth: LAAStroke.rule)
                }

                // Now line sits UNDER the blocks so it never strikes through a title.
                if let nowY {
                    let lineEndX = nowInWrapped ? (x0 + metrics.nowStubWidth) : rightX
                    var nowPath = Path()
                    nowPath.move(to: CGPoint(x: x0, y: nowY))
                    nowPath.addLine(to: CGPoint(x: lineEndX, y: nowY))
                    context.stroke(nowPath, with: .color(LAAColor.link), lineWidth: LAAStroke.ruleStrong)
                }
            }
            .frame(width: metrics.canvasOriginX + canvasWidth, height: CGFloat(scale.totalHeight))
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Gutter time labels (hidden within 12pt of the Now label).
            ForEach(ticks, id: \.self) { tick in
                let y = CGFloat(scale.y(for: tick))
                let hiddenByNow = nowY.map { abs(y - $0) < metrics.nowHideDistance } ?? false
                if !hiddenByNow {
                    let isEdge = scale.isWrappedEdge(tick)
                    Text(verbatim: LAATodayOverlapPacking.formatClock(tick))
                        .laaTextStyle(.note)
                        .fontWeight(isEdge ? .medium : .regular)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isEdge ? LAAColor.text : LAAColor.secondaryText)
                        .frame(width: metrics.gutterWidth, alignment: .trailing)
                        .position(x: metrics.gutterWidth / 2, y: y)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: metrics.canvasOriginX + canvasWidth, height: CGFloat(scale.totalHeight), alignment: .topLeading)
    }
}

/// Draws the ⌀6 Now dot on the canvas left edge and the tabular Now time in the gutter above blocks.
struct LAATodayTimelineNowOverlay: View {
    let scale: LAATodayTimelineScale
    let metrics: LAATodayTimelineMetrics
    let nowMinutes: Double?

    var body: some View {
        if let nowMinutes {
            let nowY = CGFloat(scale.y(for: nowMinutes))
            ZStack(alignment: .topLeading) {
                Circle()
                    .fill(LAAColor.link)
                    .frame(width: metrics.nowDotSize, height: metrics.nowDotSize)
                    .position(x: metrics.canvasOriginX, y: nowY)
                Text(verbatim: LAATodayOverlapPacking.formatClock(nowMinutes))
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(LAAColor.link)
                    .padding(.leading, LAASpace.s4)
                    .background(LAAColor.background)
                    .frame(width: metrics.gutterWidth, alignment: .trailing)
                    .position(x: metrics.gutterWidth / 2, y: nowY)
            }
            .frame(height: CGFloat(scale.totalHeight), alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Canon ⌀18 completion circle for Routine blocks and Anytime rows (SPEC.md section C).
struct LAATodayRoutineCheckCircle: View {
    let isDone: Bool
    let desktop: Bool
    let label: String
    let identifier: String
    let action: () -> Void

    private var scale: CGFloat { desktop ? LAAType.platformScale : 1 }
    private var circleSize: CGFloat { 18 * scale }
    private var hitSize: CGFloat { (desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea) * scale }

    var body: some View {
        Button(action: action) {
            ZStack {
                if isDone {
                    Circle()
                        .fill(LAAColor.link)
                        .frame(width: circleSize, height: circleSize)
                    LAAIconImage(.check, size: 12 * scale)
                        .foregroundStyle(LAAColor.ownBubbleText)
                } else {
                    Circle()
                        .strokeBorder(LAAColor.secondaryText, lineWidth: LAAStroke.icon * scale)
                        .frame(width: circleSize, height: circleSize)
                }
            }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: isDone ? LAACopy.Today.done : "Open"))
        .accessibilityAddTraits(isDone ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// Shared timeline block chrome for Schedule D and Routine D (SPEC.md section C, `timeline-category`).
/// Opaque fill over `surface`, 1pt outline (2pt `accent` when selected on Mac), 3pt left bar,
/// radius 4, text always in `text` / `textMuted`, non-colour category name + state cues.
struct LAATodayTimelineBlockView: View {
    let title: String
    let categoryName: String?
    let timeRange: String
    let blockPalette: LAATimelineBlockPalette
    let state: LAATodayTimelineBlockState
    let isSelected: Bool
    let isGoalLinked: Bool
    let hasCheckSlot: Bool
    let blockWidth: CGFloat
    let blockHeight: CGFloat
    let metrics: LAATodayTimelineMetrics
    let accessibilityIdentifier: String
    let onSelect: () -> Void

    private var fillColor: Color {
        switch state {
        case .normal, .current: blockPalette.tint
        case .done, .past: blockPalette.recededTint
        case .draft, .paused: LAAColor.surface
        }
    }

    private var outlineColor: Color {
        if isSelected { return LAAColor.link }
        switch state {
        case .current: return blockPalette.bar
        case .paused: return LAAColor.separator
        case .normal, .done, .past, .draft: return blockPalette.border
        }
    }

    private var barColor: Color {
        switch state {
        case .paused: return LAAColor.separator
        case .past: return blockPalette.bar.opacity(0.45)
        case .normal, .current, .done, .draft: return blockPalette.bar
        }
    }

    private var titleWeight: Font.Weight {
        switch state {
        case .current: .semibold
        case .done, .past, .paused: .regular
        case .normal, .draft: .medium
        }
    }

    private var titleColor: Color {
        switch state {
        case .done, .past, .paused: LAAColor.secondaryText
        case .normal, .current, .draft: LAAColor.text
        }
    }

    private var stateWord: String? {
        guard blockWidth >= metrics.wordMinWidth else { return nil }
        switch state {
        case .draft: return LAACopy.Today.draft
        case .paused: return LAACopy.Today.paused
        case .normal, .current, .done, .past: return nil
        }
    }

    private var hasInlineGlyphs: Bool {
        state == .paused || isGoalLinked
    }

    private var accessibilityText: String {
        var parts = [title]
        if let categoryName, !categoryName.isEmpty { parts.append(categoryName) }
        parts.append(timeRange)
        switch state {
        case .done: parts.append(LAACopy.Today.done)
        case .draft: parts.append(LAACopy.Today.draft)
        case .paused: parts.append(LAACopy.Today.paused)
        case .current: parts.append(LAACopy.Today.nowLabel)
        case .normal, .past: break
        }
        if isGoalLinked { parts.append("Goal") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let scale = metrics.platformScale
        let topPad = LAASpace.s4 * scale
        let leadingPad = 11 * scale
        let trailingPad = hasCheckSlot ? metrics.checkReservedWidth : (LAASpace.s8 * scale)
        let shape = RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
        let isDashed = !isSelected && state == .draft

        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 2 * scale) {
                HStack(alignment: .center, spacing: LAASpace.s4 * scale) {
                    Text(verbatim: title)
                        .laaTextStyle(.secondary)
                        .fontWeight(titleWeight)
                        .foregroundStyle(titleColor)
                        .lineLimit(hasInlineGlyphs ? 1 : (blockHeight >= metrics.twoLineMinHeight ? 2 : 1))
                        .multilineTextAlignment(.leading)

                    if state == .paused {
                        LAAIconImage(.pause, size: LAAIconSize.inline * scale)
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityHidden(true)
                    }
                    if isGoalLinked {
                        LAAIconImage(.link, size: LAAIconSize.inline * scale)
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityLabel(Text(verbatim: "Goal"))
                    }
                    Spacer(minLength: 0)
                }

                LAATimelineMetaRowLayout(spacing: LAASpace.s4 * scale) {
                    if let categoryName, !categoryName.isEmpty {
                        Text(verbatim: categoryName)
                            .laaTextStyle(.note)
                            .fontWeight(.regular)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1)
                    }
                    Text(verbatim: timeRange)
                        .laaTextStyle(.note)
                        .fontWeight(.regular)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                    if let word = stateWord {
                        Text(verbatim: word)
                            .laaTextStyle(.note)
                            .fontWeight(.regular)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, topPad)
            .padding(.bottom, topPad)
            .padding(.leading, leadingPad)
            .padding(.trailing, trailingPad)
            .frame(width: blockWidth, height: blockHeight, alignment: .topLeading)
            .background {
                ZStack(alignment: .leading) {
                    shape.fill(LAAColor.surface)
                    shape.fill(fillColor)
                    if isDashed {
                        Canvas { context, size in
                            var path = Path()
                            let x = metrics.leftBarWidth / 2
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: size.height))
                            context.stroke(path, with: .color(barColor),
                                           style: StrokeStyle(lineWidth: metrics.leftBarWidth, dash: [4 * scale, 3 * scale]))
                        }
                        .frame(width: metrics.leftBarWidth)
                    } else {
                        Rectangle()
                            .fill(barColor)
                            .frame(width: metrics.leftBarWidth)
                    }
                }
                .clipShape(shape)
            }
            .overlay {
                if isDashed {
                    shape.strokeBorder(outlineColor, style: StrokeStyle(lineWidth: LAAStroke.rule, dash: [3 * scale, 2 * scale]))
                } else {
                    shape.strokeBorder(outlineColor, lineWidth: isSelected ? LAAStroke.ruleStrong : LAAStroke.rule)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: accessibilityText))
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// 24-hour Schedule Day timeline (`D`) matching SPEC.md sections C & D:
/// harmonised calendar colours with 3pt left bar and calendar name, past/current/selected states,
/// capped overlap columns (`2` iPhone / `3` Mac) with wrapping and local time-axis stretch,
/// stretched-segment rails, under-block Now indicator, and non-scrolling wrapped All Day strip.
struct LAATodayDayTimelineView: View {
    let day: Date
    let events: [LAACalendarEvent]
    let canReportEmpty: Bool
    let calendars: [LAAGoogleCalendar]
    let selectedEventID: String?
    let onSelect: (LAACalendarEvent) -> Void

    @Environment(\.laaPalette) private var palette
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ScaledMetric(relativeTo: .footnote) private var scaledMinBlockHeight: CGFloat = 44
    @State private var measuredWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    /// Page margin the ground runs through to the edge of the screen or column.
    var bleed: CGFloat = 0
    @State private var join = LAATodayLiquidJoinState()
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    nonisolated static func shouldTickTimeline(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool = true
    ) -> Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive
        )
    }

    /// Resolves the focus header candidate and its minute countdown at a given instant.
    /// Strictly uses `<` comparisons on `Date` (never `<=` or `>=`).
    nonisolated static func focusHeaderState(
        events: [LAACalendarEvent],
        at now: Date
    ) -> (entry: LAATodayFocusEntry, isNow: Bool, remainingMinutes: Int)? {
        guard let candidate = LAATodayTimelineRow.focusCandidate(
            in: events.map(LAATodayFocusEntry.init(event:)),
            at: now
        ) else { return nil }
        return (
            entry: candidate.entry,
            isNow: candidate.isNow,
            remainingMinutes: candidate.entry.remainingMinutes(at: now)
        )
    }

    var body: some View {
        let metrics = LAATodayTimelineMetrics(desktop: desktop, scaledMinBlockHeight: scaledMinBlockHeight)
        let canvasW = metrics.canvasWidth(for: measuredWidth)
        let plan = LAATodayTimelineLayout.plan(
            events: events,
            for: day,
            maxColumns: metrics.maxColumns,
            canvasWidth: Double(canvasW),
            minBlockHeight: Double(metrics.minBlockHeight),
            minBlockWidth: Double(metrics.minBlockWidth),
            basePointsPerHour: Double(metrics.basePointsPerHour),
            columnGap: Double(metrics.columnGap),
            rowGap: Double(metrics.rowGap),
            blockVerticalInset: Double(metrics.blockVerticalInset),
            topInset: Double(metrics.topInset),
            bottomInset: Double(metrics.bottomInset)
        )

        let referenceNow = LAATodayClock.now()
        let dayTimedEvents = plan.timed.map(\.event)

        VStack(alignment: .leading, spacing: 0) {
            focusHeaderSection(dayTimedEvents: dayTimedEvents, onSelect: onSelect)
                .zIndex(1)
            if !plan.allDay.isEmpty {
                allDayStrip(plan.allDay, metrics: metrics)
            } else if canReportEmpty && plan.timed.isEmpty {
                // Keep the message visible when the grid scrolls to the current hour.
                Text(verbatim: LAATodayCalendarCopy.noEvents(language: appLanguage.selection))
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .padding(.horizontal, LAASpace.s4)
                    .padding(.vertical, LAASpace.s8)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    timelineGrid(plan: plan, metrics: metrics, canvasWidth: canvasW)
                        .modifier(LAATodayLiquidJoinPace(state: join))
                }
                .laaVerticalScrollOffsetChange(taken: join.taken) { join.scrolled(to: $0) }
                .scrollTargetBehavior(LAATodayLiquidJoinSnap(anchor: join.anchor, active: join.open))
                .scrollIndicators(desktop ? .automatic : .hidden)
                .accessibilityIdentifier("laa.today.timeline.scroll")
                .onAppear {
                    join.reset()
                    let target = LAATodayTimelineLayout.defaultScrollHour(events: events, now: referenceNow, on: day)
                    proxy.scrollTo("hour-\(target)", anchor: .top)
                }
                .onChange(of: plan.timed.isEmpty) { wasEmpty, isEmpty in
                    if wasEmpty && !isEmpty {
                        join.reset()
                        let target = LAATodayTimelineLayout.defaultScrollHour(events: events, now: LAATodayClock.now(), on: day)
                        proxy.scrollTo("hour-\(target)", anchor: .top)
                    }
                }
                .onChange(of: Calendar.current.startOfDay(for: day)) { _, newDay in
                    LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) { join.reset() }
                    let target = LAATodayTimelineLayout.defaultScrollHour(events: events, now: LAATodayClock.now(), on: newDay)
                    proxy.scrollTo("hour-\(target)", anchor: .top)
                }
            }
        }
        // Take the width offered, never the grid's own: the grid is drawn from this measure, and would keep
        // its first guess (a 440 pt phone's) on every narrower one.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(measuredWidth - width) > 0.5 { measuredWidth = width }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.timeline")
    }

    @ViewBuilder
    private func focusHeaderSection(
        dayTimedEvents: [LAACalendarEvent],
        onSelect: @escaping (LAACalendarEvent) -> Void
    ) -> some View {
        if Self.shouldTickTimeline(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: desktop,
            tabActive: tabActive
        ) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                focusHeaderContent(
                    dayTimedEvents: dayTimedEvents,
                    now: LAATodayClock.now(fallback: context.date),
                    onSelect: onSelect
                )
            }
        } else {
            focusHeaderContent(
                dayTimedEvents: dayTimedEvents,
                now: LAATodayClock.now(),
                onSelect: onSelect
            )
        }
    }

    @ViewBuilder
    private func focusHeaderContent(
        dayTimedEvents: [LAACalendarEvent],
        now: Date,
        onSelect: @escaping (LAACalendarEvent) -> Void
    ) -> some View {
        let flow = LAATodayExecutionFlowModel.scheduleSummary(
            entries: dayTimedEvents.map(LAATodayFocusEntry.init(event:)),
            now: now
        )
        LAATodayLiquidJoinBand(
            join: join,
            candidate: Self.focusHeaderState(events: dayTimedEvents, at: now).map { ($0.entry, $0.isNow) },
            now: now,
            bleed: bleed,
            reduceMotion: reduceMotion,
            doneCount: flow.doneCount,
            nextTitle: flow.next?.title
        ) { entry in
            if let matched = dayTimedEvents.first(where: { $0.id == entry.id }) { onSelect(matched) }
        }
    }

    private func allDayStrip(_ items: [LAACalendarEvent], metrics: LAATodayTimelineMetrics) -> some View {
        let scale = metrics.platformScale
        let hitPad = max(0, (CGFloat(LAAControl.IPhone.hitArea) - 36 * scale) / 2)
        return HStack(alignment: .top, spacing: metrics.gutterGap) {
            Text(verbatim: LAACopy.Today.allDay)
                .laaTextStyle(.note)
                .fontWeight(.regular)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(width: metrics.gutterWidth, alignment: .trailing)
                .padding(.top, LAASpace.s8 * scale)

            LAATodayFlowWrapLayout(horizontalSpacing: LAASpace.s16 * scale, verticalSpacing: LAASpace.s8 * scale) {
                ForEach(items) { event in
                    let blockPalette = LAATodayCalendarPalette.blockPalette(for: event, in: calendars, palette: palette)
                    let isSelected = selectedEventID == event.id
                    Button { onSelect(event) } label: {
                        HStack(spacing: LAASpace.s8 * scale) {
                            Rectangle()
                                .fill(blockPalette.bar)
                                .frame(width: metrics.leftBarWidth, height: 16 * scale)
                                .accessibilityHidden(true)
                            Text(verbatim: event.title)
                                .laaTextStyle(.secondary)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .foregroundStyle(isSelected ? LAAColor.link : LAAColor.text)
                                .lineLimit(1)
                        }
                        .frame(minHeight: 36 * scale, alignment: .leading)
                        .padding(.vertical, hitPad)
                        .contentShape(Rectangle())
                        .padding(.vertical, -hitPad)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("laa.calendar.event.\(event.googleID ?? event.id)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 36 * scale, alignment: .center)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
        }
    }

    @ViewBuilder
    private func timelineGrid(plan: LAATodayTimelineLayout.DayPlan, metrics: LAATodayTimelineMetrics, canvasWidth: CGFloat) -> some View {
        if Self.shouldTickTimeline(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: desktop,
            tabActive: tabActive
        ) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                timelineGridCanvas(
                    plan: plan,
                    metrics: metrics,
                    canvasWidth: canvasWidth,
                    nowDate: LAATodayClock.now(fallback: context.date)
                )
            }
        } else {
            timelineGridCanvas(
                plan: plan,
                metrics: metrics,
                canvasWidth: canvasWidth,
                nowDate: LAATodayClock.now()
            )
        }
    }

    private func timelineGridCanvas(
        plan: LAATodayTimelineLayout.DayPlan,
        metrics: LAATodayTimelineMetrics,
        canvasWidth: CGFloat,
        nowDate: Date
    ) -> some View {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: day)
        let todayStart = cal.startOfDay(for: nowDate)
        let nowMins = LAATodayTimelineLayout.nowMinutes(now: nowDate, on: day, calendar: cal)

        return ZStack(alignment: .topLeading) {
            LAATodayTimelineScrollAnchors(scale: plan.scale, prefix: "hour-")

            LAATodayTimelineAxisLayer(
                scale: plan.scale,
                metrics: metrics,
                canvasWidth: canvasWidth,
                nowMinutes: nowMins
            )

            ForEach(plan.timed) { placed in
                let hFrame = placed.horizontalFrame(canvasWidth: Double(canvasWidth), columnGap: Double(metrics.columnGap))
                let blockWidth = CGFloat(hFrame.width)
                let blockHeight = CGFloat(placed.height)
                let blockPalette = LAATodayCalendarPalette.blockPalette(for: placed.event, in: calendars, palette: palette)
                let blockState = scheduleState(for: placed, nowMinutes: nowMins, dayStart: dayStart, todayStart: todayStart)
                let isSelected = selectedEventID == placed.event.id
                let calName = LAATodayCalendarPalette.calendarName(for: placed.event, in: calendars)

                LAATodayTimelineBlockView(
                    title: placed.event.title,
                    categoryName: calName,
                    timeRange: placed.timeRangeLabel,
                    blockPalette: blockPalette,
                    state: blockState,
                    isSelected: isSelected,
                    isGoalLinked: false,
                    hasCheckSlot: false,
                    blockWidth: blockWidth,
                    blockHeight: blockHeight,
                    metrics: metrics,
                    accessibilityIdentifier: "laa.calendar.event.\(placed.event.googleID ?? placed.event.id)",
                    onSelect: { onSelect(placed.event) }
                )
                .offset(x: metrics.canvasOriginX + CGFloat(hFrame.x), y: CGFloat(placed.y))
            }

            LAATodayTimelineNowOverlay(
                scale: plan.scale,
                metrics: metrics,
                nowMinutes: nowMins
            )
        }
        .frame(width: metrics.canvasOriginX + canvasWidth, height: CGFloat(plan.scale.totalHeight), alignment: .topLeading)
    }

    private func scheduleState(
        for placed: LAATodayTimelineLayout.PlacedEvent,
        nowMinutes: Double?,
        dayStart: Date,
        todayStart: Date
    ) -> LAATodayTimelineBlockState {
        if dayStart < todayStart {
            return .past
        }
        if todayStart < dayStart {
            return .normal
        }
        guard let nowMinutes else { return .normal }
        if !(nowMinutes < placed.endMinutes) {
            return .past
        }
        if !(nowMinutes < placed.startMinutes) {
            return .current
        }
        return .normal
    }
}

/// Shared 24-hour dashed hairline rule kept for compatibility with non-Day components.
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

/// Shared hour row kept for compatibility.
struct LAATodayTimelineHourRow: View {
    let hour: Int
    let gutterWidth: CGFloat

    var body: some View {
        let label = String(format: "%02d:00", hour)
        HStack(alignment: .center, spacing: LAASpace.s8) {
            Text(verbatim: label)
                .laaTextStyle(.note)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .frame(width: gutterWidth, alignment: .trailing)
            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
        }
    }
}

/// Shared live `Now` indicator kept for compatibility.
struct LAATodayTimelineNowIndicator: View {
    let y: CGFloat
    let gutterWidth: CGFloat

    var body: some View {
        HStack(spacing: LAASpace.s8) {
            Text(verbatim: LAATodayOverlapPacking.formatClock(LAATodayRoutineEngine.nowMinutes(now: LAATodayClock.now())))
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(LAAColor.link)
                .background(LAAColor.background)
                .frame(width: gutterWidth, alignment: .trailing)
            Rectangle()
                .fill(LAAColor.link)
                .frame(height: LAAStroke.ruleStrong)
        }
        .offset(y: max(0, y - 8))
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
    @ObservedObject private var appLanguage = AppLanguageStore.shared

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
                    Text(verbatim: LAATodayMonthAccessibility.weekdayShortTitle(day, language: appLanguage.selection))
                        .laaTextStyle(.note)
                        .foregroundStyle(selected ? LAAColor.filledButtonText.opacity(0.85)
                                         : (today ? LAAColor.link : LAAColor.secondaryText))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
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
            .accessibilityLabel(Text(verbatim: today
                ? LAATodayMonthAccessibility.todayDayLabel(day, language: appLanguage.selection)
                : LAATodayMonthAccessibility.dayDateLabel(day, language: appLanguage.selection)))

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

                    if today, let minutes = LAATodayTimelineLayout.nowMinutes(now: LAATodayClock.now(), on: day) {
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

enum LAATodayMonthAccessibility {
    static func effectiveLocale(for language: AppLanguage) -> Locale {
        if let locale = language.locale { return locale }
        let shown = Bundle.main.preferredLocalizations.first ?? AppLocalizations.main.source
        let device = Locale.Language(identifier: Locale.current.language.maximalIdentifier)
        let ui = Locale.Language(identifier: Locale.Language(identifier: shown).maximalIdentifier)
        let same = device.languageCode == ui.languageCode && device.script == ui.script
        return same ? .current : Locale(identifier: shown)
    }

    enum MonthStyle {
        case abbreviated
        case full
    }

    private static func isJapanese(_ language: AppLanguage) -> Bool {
        effectiveLocale(for: language).language.languageCode?.identifier == "ja"
    }

    private static func formattedDate(
        _ date: Date,
        template: String,
        language: AppLanguage,
        timeZone: TimeZone
    ) -> String {
        let locale = effectiveLocale(for: language)
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    static func dayDateLabel(
        _ day: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        if isJapanese(language) {
            return LAADateText.string(day, .day, timeZone: timeZone)
        }
        return formattedDate(day, template: "MMMEd", language: language, timeZone: timeZone)
    }

    static func todayDayLabel(
        _ day: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let dateText = dayDateLabel(day, language: language, timeZone: timeZone)
        return AppLocalization.string("\(dateText), Today", language: language)
    }

    static func monthDayTitle(
        _ day: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        if isJapanese(language) {
            return LAADateText.string(day, .monthDay, timeZone: timeZone)
        }
        return formattedDate(day, template: "MMMd", language: language, timeZone: timeZone)
    }

    static func yearMonthTitle(
        _ date: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent,
        style: MonthStyle = .full
    ) -> String {
        if isJapanese(language) {
            return LAADateText.string(date, .yearMonth, timeZone: timeZone)
        }
        return formattedDate(date, template: style == .abbreviated ? "yMMM" : "yMMMM", language: language, timeZone: timeZone)
    }

    static func yearMonthTitle(
        year: Int,
        month: Int,
        language: AppLanguage = AppLanguage.current
    ) -> String {
        let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 15
        guard let date = calendar.date(from: comps) else {
            return isJapanese(language) ? "\(year)年\(month)月" : "\(month)/\(year)"
        }
        return yearMonthTitle(date, language: language, timeZone: utc)
    }

    static func yearTitle(
        _ year: Int,
        language: AppLanguage = AppLanguage.current
    ) -> String {
        if isJapanese(language) {
            return "\(year)年"
        }
        let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        var comps = DateComponents()
        comps.year = year
        comps.month = 6
        comps.day = 15
        guard let date = calendar.date(from: comps) else {
            return "\(year)"
        }
        return formattedDate(date, template: "y", language: language, timeZone: utc)
    }

    static func monthTitle(
        month: Int,
        language: AppLanguage = AppLanguage.current,
        style: MonthStyle = .abbreviated
    ) -> String {
        guard (1...12).contains(month) else { return "\(month)" }
        if isJapanese(language) {
            return "\(month)月"
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = effectiveLocale(for: language)
        let symbols = style == .abbreviated ? calendar.shortStandaloneMonthSymbols : calendar.standaloneMonthSymbols
        let index = month - 1
        guard symbols.indices.contains(index) else { return "\(month)" }
        return symbols[index]
    }

    static func weekdayShortTitle(
        _ day: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        if isJapanese(language) {
            return LAADateText.string(day, .weekday, timeZone: timeZone)
        }
        return formattedDate(day, template: "EEE", language: language, timeZone: timeZone)
    }

    static func weekdayLongTitle(
        _ day: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        if isJapanese(language) {
            return "\(LAADateText.string(day, .weekday, timeZone: timeZone))曜日"
        }
        return formattedDate(day, template: "EEEE", language: language, timeZone: timeZone)
    }

    static func weekRangeTitle(
        first: Date,
        last: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(first, equalTo: last, toGranularity: .month) {
            if isJapanese(language) {
                return "\(LAADateText.string(first, .monthDay, timeZone: timeZone)) – \(LAADateText.string(last, .dayNumber, timeZone: timeZone))日"
            }
            return "\(monthDayTitle(first, language: language, timeZone: timeZone)) – \(calendar.component(.day, from: last))"
        }
        if isJapanese(language) {
            let m1 = calendar.component(.month, from: first), d1 = calendar.component(.day, from: first)
            let m2 = calendar.component(.month, from: last), d2 = calendar.component(.day, from: last)
            return "\(m1)/\(d1) – \(m2)/\(d2)"
        }
        return "\(monthDayTitle(first, language: language, timeZone: timeZone)) – \(monthDayTitle(last, language: language, timeZone: timeZone))"
    }

    static func headerPrimaryTitle(
        mode: LAACalendarMode,
        selectedDate: Date,
        weekDays: [Date],
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        switch mode {
        case .day, .list:
            return monthDayTitle(selectedDate, language: language, timeZone: timeZone)
        case .week:
            guard let first = weekDays.first, let last = weekDays.last else {
                return monthDayTitle(selectedDate, language: language, timeZone: timeZone)
            }
            return weekRangeTitle(first: first, last: last, language: language, timeZone: timeZone)
        case .month:
            return yearMonthTitle(selectedDate, language: language, timeZone: timeZone, style: .abbreviated)
        case .year:
            return yearTitle(calendar.component(.year, from: selectedDate), language: language)
        }
    }

    static func headerSecondarySubtitle(
        mode: LAACalendarMode,
        selectedDate: Date,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: selectedDate)
        switch mode {
        case .day, .list:
            return "\(yearTitle(year, language: language)) · \(weekdayLongTitle(selectedDate, language: language, timeZone: timeZone))"
        case .week:
            return yearTitle(year, language: language)
        case .month, .year:
            return nil
        }
    }

    static func dayLabel(
        _ day: Date,
        eventCount: Int,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let count = AppLocalization.string("\(eventCount) events", language: language)
        return dayDateLabel(day, language: language, timeZone: timeZone) + " · " + count
    }

    static func overflowLabel(
        shown: Int,
        overflow: Int,
        language: AppLanguage = AppLanguage.current
    ) -> String {
        guard overflow > 0 else { return "" }
        let overflowCount = overflow
        if shown > 0 {
            return AppLocalization.string("+\(overflowCount) more", language: language)
        }
        return AppLocalization.string("\(overflowCount) events", language: language)
    }

    static func skippedEventsNotice(
        count: Int,
        language: AppLanguage = AppLanguage.current
    ) -> String {
        guard count > 0 else { return "" }
        return AppLocalization.string("Excluded \(count) unreadable events.", language: language)
    }

    static func weekdaySymbols(language: AppLanguage = AppLanguage.current) -> [String] {
        let locale = effectiveLocale(for: language)
        if locale.language.languageCode?.identifier == "ja" {
            return ["日", "月", "火", "水", "木", "金", "土"]
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.shortWeekdaySymbols
    }

    static func weekdayAccessibilitySymbols(language: AppLanguage = AppLanguage.current) -> [String] {
        let locale = effectiveLocale(for: language)
        if locale.language.languageCode?.identifier == "ja" {
            return ["日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"]
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.standaloneWeekdaySymbols
    }
}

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
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ScaledMetric(relativeTo: .footnote) private var dayNumberSize: CGFloat = 13

    var body: some View {
        let cal = Calendar.current
        let days = LAACalendarMode.monthGridDays(containing: selectedDate, calendar: cal)
        let buckets = LAATodayMonthLayout.eventsByDay(events, days: days, calendar: cal)
        let selectedStart = cal.startOfDay(for: selectedDate)
        let selectedEvents = buckets[selectedStart] ?? {
            let selectedEnd = cal.date(byAdding: .day, value: 1, to: selectedStart) ?? selectedStart
            return events.filter { $0.overlaps(start: selectedStart, end: selectedEnd) }
        }()

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: LAASpace.s24) {
                VStack(spacing: 0) {
                    let weekdayShort = LAATodayMonthAccessibility.weekdaySymbols(language: appLanguage.selection)
                    let weekdayFull = LAATodayMonthAccessibility.weekdayAccessibilitySymbols(language: appLanguage.selection)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 0) {
                        ForEach(Array(weekdayShort.enumerated()), id: \.offset) { index, weekday in
                            Text(verbatim: weekday)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, LAASpace.s8)
                                .accessibilityLabel(Text(verbatim: weekdayFull.indices.contains(index) ? weekdayFull[index] : weekday))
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
                    Text(verbatim: LAATodayMonthAccessibility.overflowLabel(
                        shown: shown.count,
                        overflow: overflow,
                        language: appLanguage.selection
                    ))
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 0)
            }
            // laa-design:allow oversized-button month-grid-cell
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: LAATodayMonthAccessibility.dayLabel(
            day, eventCount: events.count, language: appLanguage.selection
        )))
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
    @ObservedObject private var appLanguage = AppLanguageStore.shared

    var body: some View {
        let cal = Calendar.current
        let year = cal.component(.year, from: selectedDate)
        let columns = Array(repeating: GridItem(.flexible(), spacing: LAASpace.s12), count: desktop ? 4 : 3)
        let eventDayKeys = Self.eventDayKeys(events: events, year: year, calendar: cal)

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
                Text(verbatim: LAATodayMonthAccessibility.monthTitle(
                    month: month,
                    language: appLanguage.selection,
                    style: .abbreviated
                ))
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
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
        .accessibilityLabel(Text(verbatim: LAATodayMonthAccessibility.yearMonthTitle(
            year: cal.component(.year, from: monthStart),
            month: month,
            language: appLanguage.selection
        )))
        .accessibilityAddTraits(isSelectedMonth ? .isSelected : [])
        .accessibilityIdentifier("laa.today.year.month.\(month)")
    }

    static func eventDayKeys(events: [LAACalendarEvent], year: Int, calendar cal: Calendar = .current) -> Set<String> {
        guard !events.isEmpty,
              let yearStart = cal.date(from: DateComponents(year: year, month: 1, day: 1)),
              let yearEnd = cal.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else {
            return []
        }
        var keys = Set<String>()
        for event in events where event.overlaps(start: yearStart, end: yearEnd) {
            let clampedStart = event.start < yearStart ? yearStart : cal.startOfDay(for: event.start)
            let lastMoment = event.end.addingTimeInterval(-1)
            let clampedEnd = yearEnd < event.end ? yearEnd.addingTimeInterval(-1) : lastMoment
            var cursor = clampedStart
            var guardCount = 0
            while !(clampedEnd < cursor), guardCount < 370 {
                let components = cal.dateComponents([.year, .month, .day], from: cursor)
                if let y = components.year, let m = components.month, let d = components.day {
                    keys.insert(String(format: "%04d-%02d-%02d", y, m, d))
                }
                guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
                guardCount += 1
            }
        }
        return keys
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
    @ObservedObject private var appLanguage = AppLanguageStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            let label = Calendar.current.isDateInToday(date)
                ? LAATodayMonthAccessibility.todayDayLabel(date, language: appLanguage.selection)
                : LAATodayMonthAccessibility.dayDateLabel(date, language: appLanguage.selection)
            LAASectionHeader(label)
            if events.isEmpty {
                LAAEmptyState(message: LAATodayCalendarCopy.noEvents(language: appLanguage.selection))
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
