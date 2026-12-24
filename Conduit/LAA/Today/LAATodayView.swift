#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAATodayRefreshKey: Equatable, Sendable {
    let active: Bool
    let section: LAATodaySection
    let bridgeRevision: Int
    let mode: LAACalendarMode
    let dayStartSeconds: TimeInterval
    let fetchRangeEndSeconds: TimeInterval
    let filterSelectionRevision: Int
    let dayBoundaryRevision: Int

    init(
        active: Bool,
        section: LAATodaySection,
        bridgeRevision: Int,
        mode: LAACalendarMode,
        dayStartSeconds: TimeInterval,
        fetchRangeEndSeconds: TimeInterval = 0,
        filterSelectionRevision: Int,
        dayBoundaryRevision: Int
    ) {
        self.active = active
        self.section = section
        self.bridgeRevision = bridgeRevision
        self.mode = mode
        self.dayStartSeconds = dayStartSeconds
        self.fetchRangeEndSeconds = fetchRangeEndSeconds
        self.filterSelectionRevision = filterSelectionRevision
        self.dayBoundaryRevision = dayBoundaryRevision
    }

    static func forState(
        active: Bool,
        section: LAATodaySection,
        bridgeRevision: Int,
        mode: LAACalendarMode,
        selectedDate: Date,
        filterSelectionRevision: Int,
        dayBoundaryRevision: Int,
        calendar: Calendar = .current
    ) -> LAATodayRefreshKey {
        if section == .schedule {
            let range = mode.fetchRange(containing: selectedDate, calendar: calendar)
            return LAATodayRefreshKey(
                active: active,
                section: section,
                bridgeRevision: bridgeRevision,
                mode: mode,
                dayStartSeconds: range.start.timeIntervalSince1970,
                fetchRangeEndSeconds: range.end.timeIntervalSince1970,
                filterSelectionRevision: filterSelectionRevision,
                dayBoundaryRevision: dayBoundaryRevision
            )
        }
        return LAATodayRefreshKey(
            active: active,
            section: section,
            bridgeRevision: bridgeRevision,
            mode: mode,
            dayStartSeconds: 0,
            fetchRangeEndSeconds: 0,
            filterSelectionRevision: filterSelectionRevision,
            dayBoundaryRevision: dayBoundaryRevision
        )
    }
}

/// One phone Plan root per Plan link (`.id(planGeneration)` in the shell).
/// A sheet dismissal is a selection too: a late read must not present it again.
enum LAAPhoneCalendarSelection {
    case pending
    case resolving(LAACalendarEvent?)
    case settled(LAACalendarEvent?)

    var event: LAACalendarEvent? {
        get {
            switch self {
            case .pending: nil
            case .resolving(let event), .settled(let event): event
            }
        }
        set { self = .settled(newValue) }
    }

    mutating func beginLink(cached: LAACalendarEvent?) -> Bool {
        guard case .pending = self else { return false }
        self = .resolving(cached)
        return true
    }

    /// On failure keep an already visible cached detail, but only report the
    /// error if the user is still waiting for this particular request.
    mutating func finishLink(_ resolved: LAACalendarEvent?) -> Bool {
        guard case .resolving(let cached) = self else { return false }
        self = .settled(resolved ?? cached)
        return true
    }
}

/// The shared inline failure uses a verbatim English action outside Plan.
struct LAATodayCalendarFailure: View {
    let reason: String
    let language: AppLanguage
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: reason).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            Spacer(minLength: 0)
            Button(action: retry) { Text(verbatim: LAATodayCalendarCopy.retryAction(language: language)) }
                .laaButton(.text).fixedSize()
        }
        .accessibilityIdentifier("laa.today.error")
    }
}

struct LAATodayView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaTabBarVisible) private var tabBarVisible
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.laaMacModalPresented) private var parentMacModalPresented
    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared
    @ObservedObject private var appLanguage = AppLanguageStore.shared

    @State private var section: LAATodaySection
    @StateObject private var calendar: LAATodayCalendar
    @StateObject private var payments: LAATodayPaymentsStore
    @StateObject private var routine = LAATodayRoutineStore()
    @State private var showPairing = false
    @State private var showNewEvent = false
    @State private var paymentsCreateID = 0
    @State private var routineCreateID = 0
    @State private var dayBoundaryRevision = 0
    @State private var phoneSelection = LAAPhoneCalendarSelection.pending
    @State private var desktopSelection = LAATodayDesktopSelection.EventSelection()
    @State private var phoneContainerWidth: CGFloat = 440
    private let initialEventID: String?
    private let initialCalendarID: String?
    private let onSectionChange: ((LAATodaySection) -> Void)?
    @State private var deepLinkErrorSource: Error?
    private let automaticallyRefresh: Bool
    let openBrain: () -> Void
    let onRequestSettings: () -> Void

    nonisolated static func allowsSubTabEdgeSwipe(
        tabActive: Bool,
        desktop: Bool,
        behindSettingsCard: Bool,
        showPairing: Bool,
        showNewEvent: Bool,
        hasSelectedEvent: Bool
    ) -> Bool {
        tabActive && !desktop && !behindSettingsCard && !showPairing && !showNewEvent && !hasSelectedEvent
    }

    private var canRefresh: Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive
        )
    }

    private var refreshKey: LAATodayRefreshKey {
        LAATodayRefreshKey.forState(
            active: canRefresh,
            section: section,
            bridgeRevision: bridge.revision,
            mode: calendar.mode,
            selectedDate: calendar.selectedDate,
            filterSelectionRevision: calendar.filterSelectionRevision,
            dayBoundaryRevision: dayBoundaryRevision
        )
    }

    init(openBrain: @escaping () -> Void, onRequestSettings: @escaping () -> Void,
         initialSection: LAATodaySection? = nil,
         onSectionChange: ((LAATodaySection) -> Void)? = nil,
         initialEventID: String? = nil, initialCalendarID: String? = nil) {
        self.openBrain = openBrain
        self.onRequestSettings = onRequestSettings
        self.onSectionChange = onSectionChange
        self.initialEventID = initialEventID
        self.initialCalendarID = initialCalendarID
        #if DEBUG
        let useFixture = ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_TODAY_FIXTURE")
        self.automaticallyRefresh = !useFixture
        _section = State(initialValue: initialSection ?? LAATodaySection.launched ?? .schedule)
        _calendar = StateObject(wrappedValue: useFixture ? LAATodayCalendar.debugFixture() : LAATodayCalendar())
        _payments = StateObject(wrappedValue: useFixture ? LAATodayPaymentsStore.debugFixture() : LAATodayPaymentsStore())
        let args = ProcessInfo.processInfo.arguments
        if let selIdx = args.firstIndex(of: "-laa-today-selected"), args.indices.contains(selIdx + 1) {
            var selection = LAATodayDesktopSelection.EventSelection()
            selection.selectedID = args[selIdx + 1]
            _desktopSelection = State(initialValue: selection)
        }
        #else
        self.automaticallyRefresh = true
        _section = State(initialValue: initialSection ?? .schedule)
        _calendar = StateObject(wrappedValue: LAATodayCalendar())
        _payments = StateObject(wrappedValue: LAATodayPaymentsStore())
        #endif
    }

    #if DEBUG
    init(snapshot: LAATodayCalendar, section: LAATodaySection = .schedule,
         paymentsSnapshot: LAATodayPaymentsStore? = nil,
         routineSnapshot: LAATodayRoutineStore? = nil) {
        openBrain = {}
        onRequestSettings = {}
        onSectionChange = nil
        automaticallyRefresh = false
        initialEventID = nil
        initialCalendarID = nil
        _section = State(initialValue: section)
        _calendar = StateObject(wrappedValue: snapshot)
        _payments = StateObject(wrappedValue: paymentsSnapshot ?? LAATodayPaymentsStore())
        _routine = StateObject(wrappedValue: routineSnapshot ?? LAATodayRoutineStore())
    }
    #endif

    var body: some View {
        Group {
            if laaDesktop { desktopBody } else { phoneBody }
        }
        .environment(\.laaMacModalPresented, parentMacModalPresented || showPairing || showNewEvent)
        .laaSubTabEdgeSwipe(
            selection: $section,
            items: LAATodaySection.allCases,
            enabled: Self.allowsSubTabEdgeSwipe(
                tabActive: tabActive,
                desktop: laaDesktop,
                behindSettingsCard: behindSettingsCard,
                showPairing: showPairing,
                showNewEvent: showNewEvent,
                hasSelectedEvent: phoneSelection.event != nil
            )
        )
        .background(LAAColor.background)
        .environment(\.locale, LAADateText.locale)
        .navigationTitle(Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(laaDesktop ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if laaDesktop { toolbarContent }
        }
        .sheet(isPresented: $showPairing) { LAAPairingView().environmentObject(bridge) }
        .sheet(isPresented: $showNewEvent) {
            LAACalendarEditor(event: nil, calendars: calendar.calendars, date: calendar.selectedDate) {
                Task { await refresh(forceEvents: true) }
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .laaPhoneDetail(desktop: laaDesktop, item: $phoneSelection.event) { event in
            LAACalendarDetail(event: event, calendars: calendar.calendars) {
                Task { await refresh(forceEvents: true) }
            }
            .environmentObject(bridge)
            .laaSheetSize(.page)
        }
        .onChange(of: section) { _, next in
            onSectionChange?(next)
        }
        .onChange(of: linkRequest.generation, initial: true) { _, _ in
            // Phone event links select Schedule in openLinkedEvent, once per root.
            // Reappearing after dismissal must not reset a later section choice.
            guard laaDesktop || initialEventID == nil else { return }
            if let routed = LAATodaySection.section(for: linkRequest.url),
               linkRequest.claim(laaDesktop ? "mac.plan.section" : "phone.plan.section") != nil {
                section = routed
            }
        }
        .task(id: "\(initialCalendarID ?? ""):dedupe:\(initialEventID ?? ""):rev:\(bridge.revision)") {
            await openLinkedEvent()
        }
        .refreshable { await refresh(forceCalendars: true, forceEvents: true) }
        .task(id: refreshKey) {
            #if DEBUG
            await debugLaunch()
            #endif
            guard canRefresh else { return }
            calendar.updateToday()
            await refresh()
        }
        .onChange(of: calendar.mode) { _, mode in
            if mode == .list { calendar.selectedDate = Date() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                calendar.updateToday()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            calendar.updateToday()
            if canRefresh { dayBoundaryRevision &+= 1 }
        }
        .task(id: canRefresh) {
            guard automaticallyRefresh, canRefresh else { return }
            calendar.updateToday()
            while !Task.isCancelled {
                let now = Date()
                let startOfToday = Calendar.current.startOfDay(for: now)
                let midnight = Calendar.current.date(byAdding: .day, value: 1, to: startOfToday)
                    ?? startOfToday.addingTimeInterval(86_400)
                do { try await Task.sleep(for: .seconds(max(1, midnight.timeIntervalSince(now)))) } catch { return }
                guard !Task.isCancelled, canRefresh else { return }
                calendar.updateToday()
                dayBoundaryRevision &+= 1
            }
        }
    }

    // MARK: - Unified Chrome Toolbar (Doc+ Ratio, Separate Items on Catalyst)

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if !behindSettingsCard {
            LAASettingsToolbar(action: onRequestSettings)
            #if targetEnvironment(macCatalyst)
            if section == .schedule && !calendar.calendars.isEmpty {
                LAAChromeToolbarItem { calendarFilterMenu }
            }
            LAAChromeToolbarItem { primaryCreateButton }
            #else
            LAAChromeToolbarItem {
                HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                    if section == .schedule && !calendar.calendars.isEmpty {
                        calendarFilterMenu
                    }
                    primaryCreateButton
                }
                .fixedSize()
            }
            #endif
        }
    }

    private var calendarFilterMenu: some View {
        LAAChromeIconMenu(icon: .more, label: LAACopy.Today.visibleCalendars, identifier: "laa.calendar.filter") {
            ForEach(calendar.calendars) { item in
                Button {
                    calendar.toggleCalendarSelection(item.id)
                } label: {
                    Label { Text(verbatim: item.title) } icon: {
                        Image(systemName: calendar.selectedCalendarIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var primaryCreateButton: some View {
        switch section {
        case .schedule:
            LAAChromeIconButton(icon: .new, label: LAACopy.Today.addEvent, identifier: "laa.calendar.create") {
                showNewEvent = true
            }
            .disabled(!calendar.calendars.contains(where: \.writable))
        case .payments:
            LAAChromeIconButton(icon: .new, label: LAACopy.Today.addPayment, identifier: "laa.today.payments.create") {
                paymentsCreateID += 1
            }
            .disabled(!payments.canCreate)
        case .routine:
            LAAChromeIconButton(icon: .new, label: LAACopy.Today.addRoutine, identifier: "laa.today.routine.create") {
                routineCreateID += 1
            }
            .disabled(!routine.canCreate)
        }
    }

    // MARK: - iPhone Layout

    /// SPEC.md section D: 24pt margin on 440pt iPhone, 16pt margin on screens narrower than 430pt (390pt).
    /// Only the D views (Schedule Day, Routine) use it; the tab header chrome stays on the shared
    /// `LAASpacing.horizontal` so the title and selector sit where every other tab puts them.
    private var phoneHorizontalMargin: CGFloat {
        phoneContainerWidth >= 430 ? LAASpace.s24 : LAASpace.s16
    }

    private var phoneBody: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            // Top bar heading + 3-tab internal switcher (Schedule / Payments / Routine)
            // Single enclosing glass scope collapses LAATabHeaderRow's inner scope so iPhone Today
            // stays within the <=3 Liquid Glass cluster ceiling (top chrome, mode dock, tab bar).
            LAAGlassClusterScope(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    LAATabHeaderRow(title: LAACopy.tabTitle(.today), identifier: "laa.today.title") {
                        if !behindSettingsCard {
                            HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                                if section == .schedule && !calendar.calendars.isEmpty {
                                    calendarFilterMenu
                                }
                                primaryCreateButton
                            }
                            .fixedSize()
                        }
                    }
                    LAATodaySectionSelector(selection: $section)
                    if section == .schedule {
                        LAATodayCalendarHeaderCard(
                            calendar: calendar,
                            onMovePeriod: movePeriod,
                            onJumpToday: { calendar.jumpToToday() },
                            onSelectDate: { date in calendar.selectedDate = date }
                        )
                    }
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, LAATabHeaderLayout.topInsetIPhone)

            // Active internal tab body flows cleanly underneath the top glass surface
            Group {
                switch section {
                case .schedule:
                    // Scroll views draw under a safe-area inset even when the last
                    // row is reachable. Give the rail its own row so the time
                    // gutter and event titles never pass behind the controls.
                    VStack(spacing: 0) {
                        phoneScheduleContent
                            .frame(maxHeight: .infinity, alignment: .top)
                            .clipped()
                        LAATodayCalendarModeDock(
                            calendar: calendar,
                            onSelectMode: { mode in calendar.selectMode(mode) },
                            onToggleAgenda: { calendar.toggleAgendaList() },
                            onJumpToday: { calendar.jumpToToday() },
                            availableWidth: phoneContainerWidth - 2 * LAASpacing.horizontal
                        )
                        .padding(.horizontal, LAASpacing.horizontal)
                        .padding(.top, LAATodayLayoutMetrics.modeDockTopSpacing)
                        .padding(.bottom, LAATodayLayoutMetrics.modeDockBottomSpacing)
                        .layoutPriority(1)
                    }
                case .payments:
                    LAATodayPaymentsView(
                        store: payments,
                        createID: paymentsCreateID,
                        onCreateConsumed: { paymentsCreateID = 0 },
                        onConnect: { showPairing = true }
                    )
                    .padding(.horizontal, LAASpacing.horizontal)
                case .routine:
                    LAATodayRoutineView(
                        store: routine,
                        createID: routineCreateID,
                        onCreateConsumed: { routineCreateID = 0 },
                        onConnect: { showPairing = true }
                    )
                    .padding(.horizontal, phoneHorizontalMargin)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onChange(of: tabActive && section == .schedule && !showNewEvent) { _, browsing in
            // Abandon an outstanding lookup when the user leaves or starts composing.
            if !browsing, initialEventID != nil, case .resolving = phoneSelection {
                phoneSelection.event = nil
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(phoneContainerWidth - width) > 0.5 { phoneContainerWidth = width }
        }
        .laaTabBarClearance(tabBarVisible)
    }

    private var phoneScheduleContent: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            if let deepLinkErrorSource {
                Text(verbatim: LAATodayCalendar.message(for: deepLinkErrorSource, language: appLanguage.selection))
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
                    .padding(.horizontal, LAASpacing.horizontal)
            }
            if calendar.isLoading && !calendar.loaded {
                LAALoadingDots()
            }
            if let message = calendar.displayErrorMessage(language: appLanguage.selection) {
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    LAATodayCalendarFailure(reason: message, language: appLanguage.selection) {
                        Task { await refresh(forceCalendars: true, forceEvents: true) }
                    }
                    if bridge.status != .paired {
                        Text(verbatim: LAATodayCalendarCopy.unpairedPromptDetail(language: appLanguage.selection))
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                        Button { showPairing = true } label: {
                            Text(verbatim: LAATodayCalendarCopy.connectAction(language: appLanguage.selection))
                        }
                            .laaButton(.secondary)
                    }
                }
                .padding(.horizontal, LAASpacing.horizontal)
            }
            if calendar.skippedCount > 0 {
                Text(verbatim: LAATodayMonthAccessibility.skippedEventsNotice(
                    count: calendar.skippedCount,
                    language: appLanguage.selection
                ))
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
                    .padding(.horizontal, LAASpacing.horizontal)
            }

            Group {
                switch calendar.mode {
                case .day:
                    LAATodayDayTimelineView(
                        day: calendar.selectedDate,
                        events: calendar.events,
                        canReportEmpty: calendar.canReportEmpty,
                        calendars: calendar.calendars,
                        selectedEventID: phoneSelection.event?.id,
                        onSelect: { phoneSelection.event = $0 },
                        bleed: phoneHorizontalMargin
                    )
                case .week:
                    LAATodayWeekMatrixView(
                        selectedDate: calendar.selectedDate,
                        events: calendar.events,
                        calendars: calendar.calendars,
                        onSelectDay: { date in
                            if Calendar.current.isDate(date, inSameDayAs: calendar.selectedDate) {
                                calendar.selectMode(.day)
                            } else {
                                calendar.selectedDate = date
                            }
                        },
                        onSelectEvent: { phoneSelection.event = $0 }
                    )
                case .month:
                    LAATodayMonthCalendarView(
                        selectedDate: calendar.selectedDate,
                        events: calendar.events,
                        calendars: calendar.calendars,
                        onSelectDate: { calendar.selectedDate = $0 },
                        onSelectEvent: { phoneSelection.event = $0 }
                    )
                case .year:
                    LAATodayYearOverviewView(
                        selectedDate: calendar.selectedDate,
                        events: calendar.events,
                        onSelectMonth: { monthStart in
                            let cal = Calendar.current
                            if cal.isDate(monthStart, equalTo: Date(), toGranularity: .month) {
                                calendar.selectedDate = Date()
                            } else {
                                calendar.selectedDate = monthStart
                            }
                            calendar.selectMode(.month)
                        }
                    )
                case .list:
                    LAATodayAgendaListView(
                        days: LAACalendarMode.agendaDays(events: calendar.events, now: calendar.selectedDate),
                        events: calendar.events,
                        calendars: calendar.calendars,
                        onSelectEvent: { phoneSelection.event = $0 }
                    )
                }
            }
            .padding(.horizontal, calendar.mode == .day ? phoneHorizontalMargin : LAASpacing.horizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: - Mac Desktop Layout

    private var desktopBody: some View {
        LAATodayDesktopView(
            section: $section,
            calendar: calendar,
            payments: payments,
            routine: routine,
            selectedEventID: $desktopSelection.selectedID,
            showNewEvent: $showNewEvent,
            paymentsCreateID: $paymentsCreateID,
            routineCreateID: $routineCreateID,
            onConnect: { showPairing = true },
            openBrain: openBrain,
            linkedEvent: desktopSelection.linkedEvent,
            resolvingEventLink: desktopSelection.isResolving,
            deepLinkError: deepLinkErrorSource.map { LAATodayCalendar.message(for: $0, language: appLanguage.selection) }
        )
        .onChange(of: section == .schedule && !showNewEvent) { _, browsing in
            if !browsing, desktopSelection.isResolving { desktopSelection.selectedID = nil }
        }
        .environmentObject(bridge)
    }

    // MARK: - Actions & Refresh

    private func openLinkedEvent() async {
        guard let id = initialEventID, let calendarId = initialCalendarID, bridge.status == .paired else { return }
        let matched = calendar.events.first { $0.googleID == id && $0.calendarId == calendarId }
        let generation = linkRequest.generation
        let revision = bridge.revision
        if laaDesktop {
            // A Mac tab switch recreates the root. Do not replay a consumed link.
            guard !Task.isCancelled, let target = linkRequest.calendarEvent,
                  target.id == id, target.calendarID == calendarId,
                  linkRequest.claim("mac.plan.event") != nil,
                  desktopSelection.beginLink(calendarID: calendarId, eventID: id, cached: matched) else { return }
            section = .schedule
        } else {
            guard !Task.isCancelled, phoneSelection.beginLink(cached: matched) else { return }
            section = .schedule
        }
        defer {
            // A cancelled or superseded read must not leave range reconciliation suspended.
            if laaDesktop, desktopSelection.isResolving { desktopSelection.selectedID = nil }
        }
        do {
            let path = try LAACalendarRequest.eventPath(id: id, calendarID: calendarId)
            let response: LAABridgeResponse<LAACalendarResponse.Event> = try await bridge.request(method: "GET", path: path)
            let resolved = try response.data.value()
            if laaDesktop {
                guard !Task.isCancelled, generation == linkRequest.generation, revision == bridge.revision,
                      section == .schedule, !showNewEvent, desktopSelection.finishLink(resolved) else { return }
                if !Calendar.current.isDate(resolved.start, inSameDayAs: calendar.selectedDate) {
                    calendar.selectedDate = resolved.start
                }
            } else {
                guard !Task.isCancelled, generation == linkRequest.generation, revision == bridge.revision,
                      phoneSelection.finishLink(resolved) else { return }
            }
            deepLinkErrorSource = nil
        } catch {
            if !laaDesktop {
                guard !Task.isCancelled, generation == linkRequest.generation, revision == bridge.revision,
                      phoneSelection.finishLink(nil) else { return }
            } else {
                guard !Task.isCancelled, generation == linkRequest.generation, revision == bridge.revision,
                      section == .schedule, !showNewEvent, desktopSelection.isResolving else { return }
                // The range may have populated the linked row during the request.
                let live = calendar.events.first { $0.id == desktopSelection.selectedID }
                guard desktopSelection.finishLink(live) else { return }
            }
            deepLinkErrorSource = error
        }
    }

    private func refresh(forceCalendars: Bool = false, forceEvents: Bool = false) async {
        guard automaticallyRefresh else { return }
        switch section {
        case .schedule:
            await calendar.refresh(bridge: bridge, forceCalendars: forceCalendars, forceEvents: forceEvents)
        case .payments:
            await payments.refresh(bridge: bridge, force: forceCalendars || forceEvents)
        case .routine:
            await routine.refresh(bridge: bridge, force: forceCalendars || forceEvents)
        }
    }

    private func movePeriod(_ direction: Int) {
        calendar.selectedDate = calendar.mode.step(calendar.selectedDate, by: direction)
    }

    #if DEBUG
    /// Window shots without typing (`scripts/laa/mac-screens.sh --fixture today`):
    /// pairs with the local fixture when `-LAA_UI_TEST_ISOLATED_BRIDGE` and `-LAA_UI_TEST_PAIR_CODE`
    /// are passed. Never touches the real Keychain pairing.
    @MainActor private func debugLaunch() async {
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE"),
              let code = value("-LAA_UI_TEST_PAIR_CODE"),
              bridge.status != .paired else { return }
        try? await bridge.pair(address: LAABridgeEndpoint.defaultAddress, code: code, name: "Today UI fixture")
    }
    #endif
}
#endif
