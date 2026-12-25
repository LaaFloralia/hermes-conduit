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
    @Binding var selectedEventID: String?
    @Binding var showNewEvent: Bool
    @Binding var paymentsCreateID: Int
    @Binding var routineCreateID: Int
    let onConnect: () -> Void
    let openBrain: () -> Void
    var linkedEvent: LAACalendarEvent? = nil
    var resolvingEventLink = false
    var deepLinkError: String? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.laaMacModalPresented) private var modalPresented
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @State private var scrollTargetID: String?
    @State private var detailModalEventID: String?
    @State private var focusController = ScheduleFocusController()
    @FocusState private var listFocused: Bool

    private var effectiveModalPresented: Bool {
        Self.effectiveModalPresented(
            parentModal: modalPresented,
            detailModalEventID: detailModalEventID,
            selectedEventID: selectedEvent?.id
        )
    }

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var selectedEvent: LAACalendarEvent? {
        LAATodayDesktopSelection.resolveEvent(
            selectedID: selectedEventID,
            in: calendar.events,
            fallback: linkedEvent
        )
    }

    private var selectionReconcileKey: String {
        "\(calendar.loaded)|\(calendar.isLoading)|\(linkedEvent?.id ?? "")|\(calendar.events.map(\.id).joined(separator: ","))"
    }

    private func reconcileSelection() {
        // The current range can finish before the linked event's day is known.
        guard !resolvingEventLink else { return }
        let reconciled = LAATodayDesktopSelection.reconciledSelectionID(
            selectedEventID,
            loaded: calendar.loaded,
            isLoading: calendar.isLoading,
            events: calendar.events,
            fallback: linkedEvent
        )
        if reconciled != selectedEventID {
            selectedEventID = reconciled
        }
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
            }
        }
        .background(LAAColor.background)
        .accessibilityIdentifier("laa.today.desktop")
        .onChange(of: section) { _, next in
            if next == .schedule {
                focusController.requestClaim()
                updateListFocus()
            } else {
                focusController.cancel()
            }
        }
        .onChange(of: calendar.mode) { _, _ in
            focusController.requestClaim()
            updateListFocus()
        }
        .onDisappear {
            focusController.cancel()
        }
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

    /// Menu bar commands for Plan › Schedule on Mac: an open editor sheet, an
    /// in-flight load, or a read-only/unpaired payload must not leave ⌘⇧N or
    /// ⌘R acting behind it.
    nonisolated static func macCommands(
        paired: Bool,
        canCreate: Bool,
        loading: Bool,
        modalPresented: Bool = false,
        create: @escaping () -> Void,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: LAACopy.Today.addEvent,
            newShortcut: "n",
            newModifiers: [.command, .shift],
            canCreate: paired && canCreate && !loading && !modalPresented,
            create: create,
            canReload: paired && !loading && !modalPresented,
            reload: reload
        )
    }

    /// Cancellable, generation-guarded state machine for Plan › Schedule Mac
    /// list focus. Claims focus once when the initial/cached payload finishes
    /// loading, restores it after a modal closes, and ignores steady-state
    /// background refreshes so keyboard focus is never stolen mid-interaction.
    struct ScheduleFocusState: Equatable {
        private(set) var generation: UInt64 = 0
        private(set) var needsFocusClaim = true
        private(set) var wasModalPresented = false

        mutating func transition(loaded: Bool, loading: Bool, modalPresented: Bool) -> UInt64? {
            generation &+= 1
            if !loaded {
                needsFocusClaim = true
                return nil
            }
            if modalPresented {
                wasModalPresented = true
                return nil
            }
            if loading {
                return nil
            }
            if needsFocusClaim || wasModalPresented {
                return generation
            }
            return nil
        }

        mutating func applyQueuedClaim(token: UInt64, loaded: Bool, loading: Bool, modalPresented: Bool) -> Bool {
            guard token == generation, loaded, !loading, !modalPresented else { return false }
            needsFocusClaim = false
            wasModalPresented = false
            return true
        }

        mutating func requestClaim() {
            generation &+= 1
            needsFocusClaim = true
        }

        mutating func cancel() {
            generation &+= 1
        }
    }

    @MainActor
    final class ScheduleFocusController {
        private(set) var state = ScheduleFocusState()
        private var claimTask: Task<Void, Never>?
        private var latestLoaded = false
        private var latestLoading = false
        private var latestModal = false

        @discardableResult
        func update(
            loaded: Bool,
            loading: Bool,
            modalPresented: Bool,
            onClear: () -> Void,
            onClaim: @escaping @MainActor () -> Void
        ) -> Task<Void, Never>? {
            claimTask?.cancel()
            claimTask = nil
            latestLoaded = loaded
            latestLoading = loading
            latestModal = modalPresented
            guard let token = state.transition(loaded: loaded, loading: loading, modalPresented: modalPresented) else {
                if !loaded { onClear() }
                return nil
            }
            let task = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled else { return }
                guard self.state.applyQueuedClaim(
                    token: token,
                    loaded: self.latestLoaded,
                    loading: self.latestLoading,
                    modalPresented: self.latestModal
                ) else { return }
                onClaim()
            }
            claimTask = task
            return task
        }

        func requestClaim() {
            claimTask?.cancel()
            claimTask = nil
            state.requestClaim()
        }

        func cancel() {
            claimTask?.cancel()
            claimTask = nil
            state.cancel()
        }
    }

    nonisolated static func effectiveModalPresented(
        parentModal: Bool,
        detailModalEventID: String?,
        selectedEventID: String?
    ) -> Bool {
        parentModal || (detailModalEventID != nil && detailModalEventID == selectedEventID)
    }

    nonisolated static func setDetailModal(
        current: String?,
        eventID: String,
        presented: Bool
    ) -> String? {
        presented ? eventID : (current == eventID ? nil : current)
    }

    nonisolated static func focusStateKey(loaded: Bool, loading: Bool, modalPresented: Bool) -> String {
        "\(loaded)|\(loading)|\(modalPresented)"
    }

    private func updateListFocus() {
        focusController.update(
            loaded: calendar.loaded,
            loading: calendar.isLoading,
            modalPresented: effectiveModalPresented,
            onClear: { listFocused = false },
            onClaim: { listFocused = true }
        )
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
                        if calendar.loaded || !calendar.events.isEmpty {
                            let flow = LAATodayExecutionFlowModel.scheduleSummary(
                                events: calendar.events,
                                day: calendar.selectedDate,
                                now: LAATodayClock.now()
                            )
                            LAATodayExecutionFlowStrip(
                                stages: flow.stages,
                                identifier: "laa.today.schedule.flow"
                            ) { stage in
                                if let id = stage.targetID {
                                    selectedEventID = id
                                }
                            }
                        }
                        if let deepLinkError {
                            Text(verbatim: deepLinkError)
                                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                        }
                        if let message = calendar.displayErrorMessage(language: appLanguage.selection) {
                            LAATodayCalendarFailure(reason: message, language: appLanguage.selection) {
                                Task { await calendar.refresh(bridge: bridge, forceCalendars: true, forceEvents: true) }
                            }
                        }
                        if calendar.skippedCount > 0 {
                            Text(verbatim: LAATodayMonthAccessibility.skippedEventsNotice(
                                count: calendar.skippedCount,
                                language: appLanguage.selection
                            ))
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
                            canReportEmpty: calendar.canReportEmpty,
                            calendars: calendar.calendars,
                            selectedEventID: selectedEvent?.id,
                            onSelect: { selectedEventID = $0.id },
                            bleed: LAASpacing.horizontal
                        )
                        .padding(.horizontal, LAASpacing.horizontal)
                    }
                }
                .frame(width: primaryWidth)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(LAAColor.background)
                .accessibilityIdentifier("laa.today.desktop.list")
                .focusable()
                .focusEffectDisabled()
                .focused($listFocused)
                .onAppear {
                    focusController.requestClaim()
                    updateListFocus()
                }
                .onChange(of: Self.focusStateKey(loaded: calendar.loaded, loading: calendar.isLoading, modalPresented: effectiveModalPresented), initial: true) { _, _ in updateListFocus() }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .laaMacSectionCommands(Self.macCommands(
                    paired: bridge.status == .paired,
                    canCreate: calendar.calendars.contains(where: \.writable),
                    loading: calendar.isLoading,
                    modalPresented: effectiveModalPresented,
                    create: { showNewEvent = true },
                    reload: { Task { await calendar.refresh(bridge: bridge, forceCalendars: true, forceEvents: true) } }
                ))
                .environment(\.laaMacModalPresented, effectiveModalPresented)

                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(width: LAAStroke.rule)
                    .accessibilityHidden(true)

                Group {
                    if let selectedEvent {
                        let eventID = selectedEvent.id
                        LAACalendarDetail(event: selectedEvent, calendars: calendar.calendars, changed: {
                            Task { await calendar.refresh(bridge: bridge, forceEvents: true) }
                        }, onClose: { selectedEventID = nil }, onModalChange: { presented in
                            detailModalEventID = Self.setDetailModal(current: detailModalEventID, eventID: eventID, presented: presented)
                        })
                        .id(eventID)
                    } else {
                        Self.emptyEventDetail(language: appLanguage.selection)
                            .background(LAAColor.background)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onKeyPress(.escape) {
            guard selectedEventID != nil else { return .ignored }
            selectedEventID = nil
            listFocused = true
            return .handled
        }
        .onChange(of: selectionReconcileKey, initial: true) { _, _ in
            reconcileSelection()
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
                Text(verbatim: LAATodayTimelineMetrics.compactWeekdayTitle(calendar.selectedDate, language: appLanguage.selection))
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
                        LAAChromeIconButton(icon: .back, label: AppLocalization.string("Previous", language: appLanguage.selection),
                                            identifier: "laa.today.calendar.previous",
                                            tint: LAAColor.secondaryText, onGlass: true) {
                            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                                moveDay(-1)
                            }
                        }
                        LAAGlassGroupDivider()
                        LAAChromeIconButton(systemName: "chevron.right", label: AppLocalization.string("Next", language: appLanguage.selection),
                                            identifier: "laa.today.calendar.next",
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
                ScrollViewReader { scrollProxy in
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
                    .onChange(of: scrollTargetID) { _, id in
                        guard let id else { return }
                        scrollProxy.scrollTo(id)
                        scrollTargetID = nil
                    }
                }
            }
            .background(LAAColor.background)
            .accessibilityIdentifier("laa.today.desktop.list")
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear {
                focusController.requestClaim()
                updateListFocus()
            }
            .onChange(of: Self.focusStateKey(loaded: calendar.loaded, loading: calendar.isLoading, modalPresented: effectiveModalPresented), initial: true) { _, _ in updateListFocus() }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            // An event is not the window's one new thing — ⇧⌘N keeps ⌘N free
            // for the menu's per-section new item, and ⌘R reloads from the
            // menu like every other section.
            .laaMacSectionCommands(Self.macCommands(
                paired: bridge.status == .paired,
                canCreate: calendar.calendars.contains(where: \.writable),
                loading: calendar.isLoading,
                modalPresented: effectiveModalPresented,
                create: { showNewEvent = true },
                reload: { Task { await calendar.refresh(bridge: bridge, forceCalendars: true, forceEvents: true) } }
            ))
            .environment(\.laaMacModalPresented, effectiveModalPresented)
        } detail: {
            detail
        }
        .onKeyPress(.escape) {
            guard selectedEventID != nil else { return .ignored }
            selectedEventID = nil
            listFocused = true
            return .handled
        }
        .onChange(of: selectionReconcileKey, initial: true) { _, _ in
            reconcileSelection()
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

            if let deepLinkError {
                Text(verbatim: deepLinkError)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            }
            if let message = calendar.displayErrorMessage(language: appLanguage.selection) {
                LAATodayCalendarFailure(reason: message, language: appLanguage.selection) {
                    Task { await calendar.refresh(bridge: bridge, forceCalendars: true, forceEvents: true) }
                }
            }
            if calendar.skippedCount > 0 {
                Text(verbatim: LAATodayMonthAccessibility.skippedEventsNotice(
                    count: calendar.skippedCount,
                    language: appLanguage.selection
                ))
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            }
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.top, LAATabHeaderLayout.topInsetMac)
        .padding(.bottom, LAASpacing.horizontal)
    }

    private var unpairedInlinePrompt: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            Text(verbatim: LAATodayCalendarCopy.connectMessage(language: appLanguage.selection))
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: LAATodayCalendarCopy.unpairedPromptDetail(language: appLanguage.selection))
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Button(action: onConnect) {
                Text(verbatim: LAATodayCalendarCopy.connectAction(language: appLanguage.selection))
            }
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
                 ? LAATodayMonthAccessibility.todayDayLabel(day, language: appLanguage.selection)
                 : LAATodayMonthAccessibility.dayDateLabel(day, language: appLanguage.selection))
            if events.isEmpty {
                if calendar.canReportEmpty {
                    LAAEmptyState(message: LAATodayCalendarCopy.noEvents(language: appLanguage.selection))
                }
            } else {
                LAAListSurface {
                    ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                        if index > 0 { LAAListDivider() }
                        LAATodayDesktopEventRow(
                            event: event,
                            calendars: calendar.calendars,
                            isSelected: selectedEventID.map { LAATodayDesktopSelection.matches(event, id: $0) } ?? false,
                            onSelect: { selectedEventID = event.id }
                        )
                        .id(LAATodayDesktopSelection.rowScrollID(day: day, eventID: event.id))
                    }
                }
            }
        }
    }

    static func emptyEventDetail(language: AppLanguage) -> LAAMacEmptyDetail {
        LAAMacEmptyDetail(symbol: "calendar", title: LAATodayCalendarCopy.noEventSelected(language: language))
    }

    @ViewBuilder private var detail: some View {
        if let selectedEvent {
            let eventID = selectedEvent.id
            LAACalendarDetail(event: selectedEvent, calendars: calendar.calendars, changed: {
                Task { await calendar.refresh(bridge: bridge, forceEvents: true) }
            }, onClose: { selectedEventID = nil }, onModalChange: { presented in
                detailModalEventID = Self.setDetailModal(current: detailModalEventID, eventID: eventID, presented: presented)
            })
            .id(eventID)
        } else {
            switch calendar.mode {
            case .day:
                LAATodayDayTimelineView(
                    day: calendar.selectedDate,
                    events: calendar.events,
                    canReportEmpty: calendar.canReportEmpty,
                    calendars: calendar.calendars,
                    selectedEventID: selectedEventID,
                    onSelect: { selectedEventID = $0.id },
                    bleed: LAASpace.s24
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
                if let message = calendar.displayErrorMessage(language: appLanguage.selection) {
                    VStack(spacing: LAASpace.s12) {
                        Image(systemName: "calendar.badge.exclamationmark")
                            .font(.system(size: LAACanvas.mac.number, weight: .light)).foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: message).multilineTextAlignment(.center).foregroundStyle(LAAColor.text)
                        Button { Task { await calendar.refresh(bridge: bridge, forceCalendars: true, forceEvents: true) } } label: {
                            Text(verbatim: LAATodayCalendarCopy.retryAction(language: appLanguage.selection))
                        }
                            .laaGlassButton(prominent: true)
                    }
                    .padding(LAASpace.s32).frame(maxWidth: 560)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Self.emptyEventDetail(language: appLanguage.selection)
                }
            }
        }
    }

    private var monthOverview: some View {
        let monthRange = LAACalendarMode.month.range(containing: calendar.selectedDate)
        let days = (0..<42).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: monthRange.start) }
        let eventsByDay = LAATodayMonthLayout.eventsByDay(calendar.events, days: days)
        let month = LAATodayMonthAccessibility.yearMonthTitle(calendar.selectedDate, language: appLanguage.selection)
        let weekdayShort = LAATodayMonthAccessibility.weekdaySymbols(language: appLanguage.selection)
        let weekdayFull = LAATodayMonthAccessibility.weekdayAccessibilitySymbols(language: appLanguage.selection)
        return GeometryReader { proxy in
            let metrics = LAATodayMonthLayout.metrics(for: proxy.size)
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    Text(verbatim: month).font(LAAType.title(month)).foregroundStyle(LAAColor.text)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 1) {
                        ForEach(Array(weekdayShort.enumerated()), id: \.offset) { index, symbol in
                            Text(verbatim: symbol).laaTextStyle(.secondary).fontWeight(.semibold)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(LAAColor.subtleSurface)
                                .accessibilityLabel(Text(verbatim: weekdayFull.indices.contains(index) ? weekdayFull[index] : symbol))
                        }
                        ForEach(days, id: \.timeIntervalSince1970) { day in
                            LAATodayDesktopMonthCell(
                                day: day,
                                events: eventsByDay[day] ?? [],
                                calendars: calendar.calendars,
                                inMonth: Calendar.current.isDate(day, equalTo: calendar.selectedDate, toGranularity: .month),
                                selected: Calendar.current.isDate(day, inSameDayAs: calendar.selectedDate),
                                today: Calendar.current.isDateInToday(day),
                                metrics: metrics,
                                colorScheme: colorScheme,
                                onSelect: { calendar.selectedDate = day; selectedEventID = nil }
                            )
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

    private func moveDate(_ direction: Int) {
        calendar.selectedDate = calendar.mode.step(calendar.selectedDate, by: direction)
        selectedEventID = nil
    }

    private func move(_ delta: Int) {
        let rows = LAATodayDesktopSelection.navigableRows(for: days, events: calendar.events)
        if let next = LAATodayDesktopSelection.stepSelection(currentID: selectedEventID, delta: delta, rows: rows) {
            selectedEventID = next.eventID
            scrollTargetID = next.scrollID
        }
    }
}

/// Keeps pointer hover state local to each schedule row so moving the cursor
/// across the desktop agenda list does not redraw the parent split view.
private struct LAATodayDesktopEventRow: View {
    let event: LAACalendarEvent
    let calendars: [LAAGoogleCalendar]
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: LAASpace.s12) {
                RoundedRectangle(cornerRadius: LAARadius.small)
                    .fill(LAATodayCalendarPalette.accent(for: event, in: calendars))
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
            .background(isSelected ? LAAColor.selectionFill : (hovered ? LAAColor.subtleSurface : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("laa.calendar.event.\(event.googleID ?? event.id)")
    }
}

/// Keeps pointer hover state local to each month grid cell so moving across
/// the 42-day grid does not re-bucket events or redraw the split view.
private struct LAATodayDesktopMonthCell: View {
    let day: Date
    let events: [LAACalendarEvent]
    let calendars: [LAAGoogleCalendar]
    let inMonth: Bool
    let selected: Bool
    let today: Bool
    let metrics: LAATodayMonthLayout.Metrics
    let colorScheme: ColorScheme
    let onSelect: () -> Void
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @State private var hovered = false

    var body: some View {
        let displayed = LAATodayMonthLayout.displayedEvents(total: events.count, slots: metrics.visibleEventSlots)
        Button(action: onSelect) {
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
                            let tint = LAATodayCalendarPalette.cardTint(for: event, in: calendars, colorScheme: colorScheme)
                            HStack(spacing: LAASpace.s4) {
                                RoundedRectangle(cornerRadius: LAARadius.small)
                                    .fill(LAATodayCalendarPalette.accent(for: event, in: calendars))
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
                    Text(verbatim: LAATodayMonthAccessibility.overflowLabel(
                        shown: displayed.shown,
                        overflow: displayed.overflow,
                        language: appLanguage.selection
                    ))
                        .laaTextStyle(.note)
                        .foregroundStyle(displayed.shown > 0 ? LAAColor.secondaryText : LAAColor.link)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(LAASpace.s8)
            .frame(maxWidth: .infinity, minHeight: metrics.cellHeight, alignment: .topLeading)
            .background(selected ? LAAColor.selectionFill : (hovered || today ? LAAColor.subtleSurface : LAAColor.background))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: LAATodayMonthAccessibility.dayLabel(
            day, eventCount: events.count, language: appLanguage.selection
        )))
    }
}

/// Pure selection, deep-link reconciliation, and keyboard-navigation logic for
/// Mac Plan › Schedule so both Day and Week/Month/List splits follow one rule.
enum LAATodayDesktopSelection {
    /// One Mac Plan root per link. Every write through the split's binding,
    /// including Escape or selecting the same row again, supersedes the read.
    struct EventSelection {
        private enum Phase { case pending, resolving, settled }
        private var phase = Phase.pending
        private var id: String?
        private(set) var linkedEvent: LAACalendarEvent?

        var isResolving: Bool { phase == .resolving }
        var selectedID: String? {
            get { id }
            set {
                phase = .settled
                if newValue != id { linkedEvent = nil }
                id = newValue
            }
        }

        mutating func beginLink(calendarID: String, eventID: String, cached: LAACalendarEvent?) -> Bool {
            guard phase == .pending else { return false }
            phase = .resolving
            // The same Google ID may occur on more than one calendar.
            id = cached?.id ?? "\(calendarID):\(eventID)"
            linkedEvent = cached
            return true
        }

        mutating func finishLink(_ event: LAACalendarEvent?) -> Bool {
            guard isResolving else { return false }
            phase = .settled
            linkedEvent = event ?? linkedEvent
            id = linkedEvent?.id
            return true
        }
    }

    struct NavigableRow: Equatable {
        let eventID: String
        let googleID: String?
        let scrollID: String
    }

    static func rowScrollID(day: Date, eventID: String) -> String {
        "\(Int(day.timeIntervalSince1970)):\(eventID)"
    }

    static func matches(_ event: LAACalendarEvent, id: String) -> Bool {
        event.id == id || event.googleID == id
    }

    /// Resolves the detail pane's event from loaded `events` (matching `id` or
    /// `googleID`), falling back to an explicitly fetched deep-linked event
    /// while its day's range refresh is still in flight.
    static func resolveEvent(
        selectedID: String?,
        in events: [LAACalendarEvent],
        fallback: LAACalendarEvent? = nil
    ) -> LAACalendarEvent? {
        guard let selectedID else { return nil }
        if let direct = events.first(where: { $0.id == selectedID }) { return direct }
        if let byGoogleID = events.first(where: { $0.googleID == selectedID }) { return byGoogleID }
        if let fallback, matches(fallback, id: selectedID) { return fallback }
        return nil
    }

    /// Preserves an in-flight selection until the active range finishes loading,
    /// then drops it only if neither the loaded range nor the deep-link fallback
    /// contains a matching `id` or `googleID`.
    static func reconciledSelectionID(
        _ selectedID: String?,
        loaded: Bool,
        isLoading: Bool,
        events: [LAACalendarEvent],
        fallback: LAACalendarEvent? = nil
    ) -> String? {
        guard let selectedID else { return nil }
        guard loaded && !isLoading else { return selectedID }
        return resolveEvent(selectedID: selectedID, in: events, fallback: fallback) != nil ? selectedID : nil
    }

    /// Collects the events shown in `days` in display order, deduplicating
    /// multi-day events on their first visible day so arrow keys step cleanly
    /// through what is actually on screen.
    static func navigableRows(
        for days: [Date],
        events: [LAACalendarEvent],
        calendar: Calendar = .current
    ) -> [NavigableRow] {
        guard !days.isEmpty, !events.isEmpty else { return [] }
        var seen = Set<String>()
        var rows: [NavigableRow] = []
        for day in days {
            guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            for event in events where event.overlaps(start: day, end: end) {
                guard seen.insert(event.id).inserted else { continue }
                rows.append(NavigableRow(
                    eventID: event.id,
                    googleID: event.googleID,
                    scrollID: rowScrollID(day: day, eventID: event.id)
                ))
            }
        }
        return rows
    }

    static func stepSelection(
        currentID: String?,
        delta: Int,
        rows: [NavigableRow]
    ) -> NavigableRow? {
        let currentIndex = currentID.flatMap { target in
            rows.firstIndex { $0.eventID == target || $0.googleID == target }
        }
        guard let next = LAAWorkDesktopList.next(current: currentIndex, count: rows.count, delta: delta) else {
            return nil
        }
        return rows[next]
    }
}

/// Pure selection reconciliation and keyboard-navigation logic shared by Mac
/// Plan › Payments, Routine, and Goals split views so every sub-tab honours
/// Escape, keeps row highlights in sync with the detail pane, and steps
/// cleanly with ↑/↓/Return.
enum LAATodaySubtabDesktopSelection {
    /// Reconciles the current desktop selection against loaded items.
    /// Keeps `current` if it still exists in `availableIDs`; keeps `nil` after
    /// an explicit Escape/Close (`userCleared == true`); otherwise selects
    /// `preferredID` when present or falls back to the first navigable/available item.
    static func reconcile(
        current: String?,
        availableIDs: [String],
        preferredID: String? = nil,
        navigableIDs: [String]? = nil,
        userCleared: Bool
    ) -> String? {
        if let current, availableIDs.contains(current) { return current }
        guard !userCleared else { return nil }
        if let preferredID, availableIDs.contains(preferredID) { return preferredID }
        let ordered = navigableIDs ?? availableIDs
        return ordered.first ?? availableIDs.first
    }

    /// Steps through deduplicated `navigableIDs` for ↑ (`delta: -1`) or ↓ (`delta: 1`).
    static func step(current: String?, navigableIDs: [String], delta: Int) -> String? {
        let unique = deduplicated(navigableIDs)
        guard !unique.isEmpty else { return nil }
        let index = current.flatMap { unique.firstIndex(of: $0) }
        guard let next = LAAWorkDesktopList.next(current: index, count: unique.count, delta: delta) else {
            return nil
        }
        return unique[next]
    }

    /// Re-opens the preferred or first visible item on Return after Escape,
    /// leaving an existing selection unchanged.
    static func returnSelection(
        current: String?,
        preferredID: String? = nil,
        navigableIDs: [String]
    ) -> String? {
        guard current == nil else { return nil }
        let unique = deduplicated(navigableIDs)
        if let preferredID, unique.contains(preferredID) { return preferredID }
        return unique.first
    }

    static func deduplicated(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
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
    /// Never shows an overflow indicator without at least one title above it.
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
