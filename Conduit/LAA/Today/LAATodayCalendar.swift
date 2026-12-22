#if LAA_BUILD
import Combine
import Foundation
import WidgetKit

enum LAACalendarRequest {
    static func eventPath(id: String, calendarID: String? = nil) throws -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !id.isEmpty, id.utf8.count <= 1024,
              let segment = id.addingPercentEncoding(withAllowedCharacters: unreserved) else { throw LAABridgeError.invalidResponse }
        var path = "/v1/calendar/events/" + segment
        if let calendarID {
            guard !calendarID.isEmpty, calendarID.utf8.count <= 1024,
                  let query = calendarID.addingPercentEncoding(withAllowedCharacters: unreserved) else { throw LAABridgeError.invalidResponse }
            path += "?calendarId=" + query
        }
        return path
    }
}

struct LAACalendarResponse: Codable {
    struct Event: Codable {
        let id: String
        let title: String
        let start: String
        let end: String
        let allDay: Bool
        let location: String?

        var calendarId: String? = nil
        var description: String? = nil
        var meetingLink: String? = nil
        var etag: String? = nil
        var attendees: [LAACalendarAttendee]? = nil
        var attachments: [LAACalendarAttachment]? = nil
        var recurrence: [String]? = nil
        var recurringEventId: String? = nil
        var timeZone: String? = nil

        private static let isoLock = NSLock()
        private static let isoFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            return f
        }()
        private static let isoFractionalFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions.insert(.withFractionalSeconds)
            return f
        }()

        private static func parseISO8601(_ text: String) -> Date? {
            isoLock.lock()
            defer { isoLock.unlock() }
            if let value = isoFormatter.date(from: text) { return value }
            return isoFractionalFormatter.date(from: text)
        }

        private static func parseAllDayYMD(_ text: String, calendar: Calendar) -> Date? {
            let bytes = Array(text.utf8)
            guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
            func digits(_ range: Range<Int>) -> Int? {
                var value = 0
                for idx in range {
                    let b = bytes[idx]
                    guard b >= 48 && b <= 57 else { return nil }
                    value = value * 10 + Int(b - 48)
                }
                return value
            }
            guard let year = digits(0..<4), let month = digits(5..<7), let day = digits(8..<10) else { return nil }
            let components = DateComponents(year: year, month: month, day: day)
            guard let value = calendar.date(from: components),
                  calendar.component(.year, from: value) == year,
                  calendar.component(.month, from: value) == month,
                  calendar.component(.day, from: value) == day else { return nil }
            return value
        }

        func value(calendar inputCalendar: Calendar = .current) throws -> LAACalendarEvent {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = inputCalendar.timeZone
            func date(_ text: String) -> Date? {
                if allDay {
                    return Self.parseAllDayYMD(text, calendar: calendar)
                }
                return Self.parseISO8601(text)
            }
            guard let first = date(start), let last = date(end), first < last else { throw LAABridgeError.invalidResponse }
            var event = LAACalendarEvent(id: calendarId.map { $0 + ":" + id } ?? id, title: title, start: first, end: last, allDay: allDay, location: location)
            event.googleID = id; event.calendarId = calendarId; event.notes = description; event.meetingLink = meetingLink
            event.etag = etag; event.attendees = attendees; event.attachments = attachments; event.recurrence = recurrence
            event.recurringEventId = recurringEventId; event.timeZone = timeZone
            return event
        }
    }
    let items: [Event]
    var skippedCount: Int? = nil
}

enum LAATodayCalendarCopy {
    private static func isJapanese(_ language: AppLanguage) -> Bool {
        LAATodayMonthAccessibility.effectiveLocale(for: language).language.languageCode?.identifier == "ja"
    }

    static func connectMessage(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "Macと未接続です" : "Disconnected"
    }

    static func unpairedPromptDetail(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "設定からMacに接続してください" : "Connect to your Mac from Settings."
    }

    static func connectAction(language: AppLanguage) -> String {
        isJapanese(language) ? "Macに接続" : "Connect to Mac"
    }

    static func retryAction(language: AppLanguage) -> String {
        isJapanese(language) ? "再試行" : "Retry"
    }

    static func noEvents(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "予定はありません" : "No Events"
    }

    static func noEventSelected(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "予定を選んでください。" : "Select an event."
    }

    static func errorMessage(for error: Error, language: AppLanguage = AppLanguage.current) -> String {
        let ja = isJapanese(language)
        if let error = error as? LAABridgeHTTPError {
            switch error.code {
            case "calendar_not_configured":
                return ja ? "Googleカレンダーは未連携です" : "Google Calendar is not connected."
            case "calendar_auth_required":
                return ja ? "Googleカレンダーの再認証が必要です" : "Google Calendar needs to be re-authenticated."
            case "calendar_access_denied":
                return ja ? "カレンダーの読み取り権限がありません" : "No permission to read this calendar."
            case "calendar_unavailable":
                return ja ? "Googleカレンダーに接続できません" : "Can't connect to Google Calendar."
            case "calendar_not_found":
                return ja ? "予定が見つかりません" : "Event not found."
            case "calendar_conflict":
                return ja ? "予定が別の場所で変更されました" : "This event was changed elsewhere."
            case "calendar_too_many_events":
                return ja ? "予定が多すぎます。表示するカレンダーを減らしてください。" : "Too many events. Reduce the number of visible calendars."
            case "calendar_invalid_response":
                return ja ? "カレンダーの応答を読み取れません" : "Couldn't read the calendar response."
            default:
                if error.status == 401 {
                    return ja ? "Macへの再接続が必要です" : "Please reconnect to your Mac."
                }
                if error.status == 403 {
                    return ja ? "この端末にはカレンダーの権限がありません" : "This device doesn't have permission for Calendar."
                }
                if error.status == 404 {
                    return ja ? "Macのカレンダー連携の更新が必要です" : "Update the calendar integration on your Mac."
                }
            }
        }
        if let error = error as? LAABridgeError, error == .unauthorized || error == .revoked {
            return ja ? "Macへの再接続が必要です" : "Please reconnect to your Mac."
        }
        return ja ? "予定を読み取れませんでした。再試行してください。" : "Couldn't load events. Please try again."
    }
}

@MainActor final class LAATodayCalendar: ObservableObject {
    private enum ErrorState {
        case unpaired
        case failure(Error)
        #if DEBUG
        case fixture(String)
        #endif
    }

    @Published private(set) var events: [LAACalendarEvent] = []
    @Published private(set) var isLoading = false
    // Keep the cause, not a translation captured at fetch time.
    @Published private var lastErrorState: ErrorState?
    var errorMessage: String? { displayErrorMessage() }
    var canReportEmpty: Bool { loaded && !isLoading && lastErrorState == nil && skippedCount == 0 }
    @Published private(set) var loaded = false
    @Published private(set) var skippedCount = 0
    @Published private(set) var calendars: [LAAGoogleCalendar] = []
    @Published var selectedCalendarIDs: Set<String> = []
    /// Incremented only on explicit user toggles in the calendar filter menu, never on
    /// programmatic cache hydration or initial `/v1/calendar/calendars` seeding, so
    /// SwiftUI `.task(id:)` never cancels and re-runs itself mid-refresh.
    @Published private(set) var filterSelectionRevision = 0
    @Published var selectedDate = Date()
    /// Today › 予定 opens on the CollectUI Day timeline with its cohesive Liquid Glass
    /// week strip and large date surface; Week, Month, Year and Agenda stay one tap away.
    @Published var mode: LAACalendarMode = .day
    /// Remembers the last non-list calendar mode when toggling between Agenda and Calendar.
    @Published private(set) var lastCalendarMode: LAACalendarMode = .day
    static let calendarsCacheTTL: TimeInterval = 60
    static let eventsCacheTTL: TimeInterval = 30
    private static let queryISOLock = NSLock()
    private static let queryISOFormatter = ISO8601DateFormatter()
    private var cacheKey: String?
    private var calendarsFetchedAt: Date?
    private var calendarsFetchedRevision: Int?
    private var lastEventsRequestKey: String?
    private var eventsFetchedAt: Date?
    private var eventsFetchedRevision: Int?
    private var generation = 0
    private var currentDay = Calendar.current.startOfDay(for: Date())

    private nonisolated static func formatQueryISO(_ date: Date) -> String {
        queryISOLock.lock()
        defer { queryISOLock.unlock() }
        return queryISOFormatter.string(from: date)
    }

    init() {
        #if DEBUG
        if let launched = LAACalendarMode.launched {
            mode = launched
            if launched != .list { lastCalendarMode = launched }
        }
        #endif
    }

    func selectMode(_ next: LAACalendarMode) {
        if next != .list { lastCalendarMode = next }
        mode = next
    }

    func toggleAgendaList() {
        if mode == .list {
            mode = lastCalendarMode
        } else {
            lastCalendarMode = mode
            mode = .list
        }
    }

    func jumpToToday(now: Date = Date(), calendar: Calendar = .current) {
        selectedDate = now
        currentDay = calendar.startOfDay(for: now)
    }

    func isViewingToday(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch mode {
        case .day, .list:
            return calendar.isDate(selectedDate, inSameDayAs: now)
        case .week:
            return calendar.isDate(selectedDate, equalTo: now, toGranularity: .weekOfYear)
        case .month:
            return calendar.isDate(selectedDate, equalTo: now, toGranularity: .month)
        case .year:
            return calendar.isDate(selectedDate, equalTo: now, toGranularity: .year)
        }
    }

    /// Preserve deliberately browsed weeks/months; the agenda always follows today.
    @discardableResult func updateToday(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: now)
        guard day != currentDay else { return false }
        if mode == .list || calendar.isDate(selectedDate, inSameDayAs: currentDay) { selectedDate = day }
        currentDay = day
        return true
    }

    static func requestPath(now: Date = Date(), calendar: Calendar = .current) -> String {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start
        var parts = URLComponents()
        parts.path = "/v1/calendar/events"
        parts.queryItems = [URLQueryItem(name: "start", value: formatQueryISO(start)),
                           URLQueryItem(name: "end", value: formatQueryISO(end))]
        return parts.string ?? "/v1/calendar/events"
    }

    func toggleCalendarSelection(_ id: String) {
        if selectedCalendarIDs.contains(id) {
            selectedCalendarIDs.remove(id)
        } else {
            selectedCalendarIDs.insert(id)
        }
        lastEventsRequestKey = nil
        eventsFetchedAt = nil
        filterSelectionRevision &+= 1
    }

    /// Reuses the in-memory calendar list for short navigation bursts (day taps,
    /// mode switches, filter toggles) within `ttl` on the same bridge revision,
    /// while forcing a fresh `/v1/calendar/calendars` read on first session load,
    /// pull-to-refresh, explicit retry, bridge reconnect, or empty calendar list.
    nonisolated static func shouldFetchCalendars(
        hasCalendars: Bool,
        fetchedAt: Date?,
        fetchedRevision: Int?,
        bridgeRevision: Int,
        force: Bool,
        now: Date = Date(),
        ttl: TimeInterval = calendarsCacheTTL
    ) -> Bool {
        if force || !hasCalendars { return true }
        guard let fetchedAt, fetchedRevision == bridgeRevision else { return true }
        let elapsed = now.timeIntervalSince(fetchedAt)
        return elapsed < 0 || !(elapsed < ttl)
    }

    /// Reuses already-loaded events for the exact same `(range, selectedCalendarIDs)`
    /// within `ttl` on the same bridge revision so switching sub-tabs (Schedule <->
    /// Payments <-> Routine) or tapping sibling days in an already-fetched week/month
    /// avoids redundant Bridge + Google Calendar round-trips.
    nonisolated static func shouldFetchEvents(
        requestKey: String,
        lastRequestKey: String?,
        loaded: Bool,
        fetchedAt: Date?,
        fetchedRevision: Int?,
        bridgeRevision: Int,
        force: Bool,
        now: Date = Date(),
        ttl: TimeInterval = eventsCacheTTL
    ) -> Bool {
        if force || !loaded || lastRequestKey != requestKey { return true }
        guard let fetchedAt, fetchedRevision == bridgeRevision else { return true }
        let elapsed = now.timeIntervalSince(fetchedAt)
        return elapsed < 0 || !(elapsed < ttl)
    }

    func refresh(bridge: LAABridgeSession, forceCalendars: Bool = false, forceEvents: Bool = false, now: Date = Date()) async {
        guard bridge.status == .paired, let deviceID = bridge.deviceID else {
            cacheKey = nil; calendars = []; selectedCalendarIDs = []
            calendarsFetchedAt = nil; calendarsFetchedRevision = nil
            lastEventsRequestKey = nil; eventsFetchedAt = nil; eventsFetchedRevision = nil
            await refresh(isPaired: false) { LAACalendarResponse(items: []) }; return
        }
        let identity = deviceID + ":calendar"
        if cacheKey != identity {
            cacheKey = identity
            calendarsFetchedAt = nil
            calendarsFetchedRevision = nil
            lastEventsRequestKey = nil
            eventsFetchedAt = nil
            eventsFetchedRevision = nil
            let cached = LAAGoogleCache.read(LAACalendarLocalState.self, key: identity)
            calendars = cached?.calendars ?? []; selectedCalendarIDs = Set(cached?.selectedIDs ?? [])
            events = cached?.events ?? []; skippedCount = cached?.skippedCount ?? 0; loaded = cached != nil
        }
        let needCalendars = Self.shouldFetchCalendars(
            hasCalendars: !calendars.isEmpty,
            fetchedAt: calendarsFetchedAt,
            fetchedRevision: calendarsFetchedRevision,
            bridgeRevision: bridge.revision,
            force: forceCalendars,
            now: now
        )
        let previewRange = mode.fetchRange(containing: selectedDate)
        let previewKey = Self.eventsRequestKey(range: previewRange, calendarIDs: selectedCalendarIDs)
        if !needCalendars,
           !selectedCalendarIDs.isEmpty,
           lastErrorState == nil,
           !Self.shouldFetchEvents(
               requestKey: previewKey,
               lastRequestKey: lastEventsRequestKey,
               loaded: loaded,
               fetchedAt: eventsFetchedAt,
               fetchedRevision: eventsFetchedRevision,
               bridgeRevision: bridge.revision,
               force: forceEvents || forceCalendars,
               now: now
           ) {
            return
        }
        isLoading = true; lastErrorState = nil
        generation += 1; let current = generation
        defer { if current == generation { isLoading = false } }
        do {
            if needCalendars {
                let list: LAABridgeResponse<LAAGoogleCalendarList> = try await bridge.request(method: "GET", path: "/v1/calendar/calendars")
                guard current == generation, !Task.isCancelled else { return }
                let previous = Set(calendars.map(\.id))
                calendars = list.data.items
                if previous.isEmpty { selectedCalendarIDs = Set(calendars.filter(\.selected).map(\.id)) }
                else { selectedCalendarIDs.formIntersection(Set(calendars.map(\.id))) }
                calendarsFetchedAt = now
                calendarsFetchedRevision = bridge.revision
            }
            if selectedCalendarIDs.isEmpty {
                events = []; skippedCount = 0; loaded = true
                lastEventsRequestKey = nil; eventsFetchedAt = now; eventsFetchedRevision = bridge.revision
                saveLocal()
                LAACalendarSnapshot.save(nil)
                WidgetCenter.shared.reloadTimelines(ofKind: "LAANextEvent")
                return
            }
            let range = mode.fetchRange(containing: selectedDate)
            let requestKey = Self.eventsRequestKey(range: range, calendarIDs: selectedCalendarIDs)
            if !Self.shouldFetchEvents(
                requestKey: requestKey,
                lastRequestKey: lastEventsRequestKey,
                loaded: loaded,
                fetchedAt: eventsFetchedAt,
                fetchedRevision: eventsFetchedRevision,
                bridgeRevision: bridge.revision,
                force: forceEvents || forceCalendars,
                now: now
            ) {
                return
            }
            var parts = URLComponents(); parts.path = "/v1/calendar/events"
            parts.queryItems = [URLQueryItem(name: "start", value: Self.formatQueryISO(range.start)), URLQueryItem(name: "end", value: Self.formatQueryISO(range.end))]
                + selectedCalendarIDs.sorted().map { URLQueryItem(name: "calendarId", value: $0) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let requestPath = parts.string else { throw LAABridgeError.invalidAddress }
            let response: LAABridgeResponse<LAACalendarResponse> = try await bridge.request(method: "GET", path: requestPath, timeout: 30)
            let values = try response.data.items.map { try $0.value() }.sorted { $0.start < $1.start }
            guard current == generation, !Task.isCancelled else { return }
            events = values; skippedCount = response.data.skippedCount ?? 0; loaded = true
            lastEventsRequestKey = requestKey
            eventsFetchedAt = now
            eventsFetchedRevision = bridge.revision
            saveLocal()
            // Only publish a next-event snapshot when this range contains now (avoid Foundation Date >=).
            if !(now < range.start) && range.end > now {
                LAACalendarSnapshot.save(.init(updatedAt: now, events: values))
                WidgetCenter.shared.reloadTimelines(ofKind: "LAANextEvent")
            }
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            lastErrorState = .failure(error)
        }
    }

    nonisolated static func eventsRequestKey(range: DateInterval, calendarIDs: Set<String>) -> String {
        let startSec = Int64(range.start.timeIntervalSince1970.rounded())
        let endSec = Int64(range.end.timeIntervalSince1970.rounded())
        return "\(startSec):\(endSec):" + calendarIDs.sorted().joined(separator: ",")
    }

    private func saveLocal() {
        guard let cacheKey else { return }
        LAAGoogleCache.save(LAACalendarLocalState(calendars: calendars, selectedIDs: Array(selectedCalendarIDs), events: events, skippedCount: skippedCount), key: cacheKey)
    }

    func refresh(isPaired: Bool, now: Date = Date(), load: () async throws -> LAACalendarResponse) async {
        generation += 1
        let current = generation
        lastErrorState = nil
        guard isPaired else {
            events = []; skippedCount = 0; loaded = false
            LAACalendarSnapshot.save(nil)
            WidgetCenter.shared.reloadTimelines(ofKind: "LAANextEvent")
            isLoading = false
            lastErrorState = .unpaired
            return
        }
        isLoading = true
        defer { if current == generation { isLoading = false } }
        do {
            let response = try await load()
            let values = try response.items.map { try $0.value() }.sorted { $0.start < $1.start }
            guard current == generation, !Task.isCancelled else { return }
            events = values; loaded = true
            LAACalendarSnapshot.save(.init(updatedAt: now, events: values))
            WidgetCenter.shared.reloadTimelines(ofKind: "LAANextEvent")
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            lastErrorState = .failure(error)
        }
    }

    func displayErrorMessage(language: AppLanguage = AppLanguage.current) -> String? {
        switch lastErrorState {
        case .unpaired:
            return LAATodayCalendarCopy.connectMessage(language: language)
        case .failure(let error):
            return Self.message(for: error, language: language)
        #if DEBUG
        case .fixture(let message):
            return message
        #endif
        case nil:
            return nil
        }
    }

    static func message(for error: Error, language: AppLanguage = AppLanguage.current) -> String {
        LAATodayCalendarCopy.errorMessage(for: error, language: language)
    }

    #if DEBUG
    init(eventsForTesting: [LAACalendarEvent]? = nil, errorForTesting: String? = nil, calendarsForTesting: [LAAGoogleCalendar] = []) {
        calendars = calendarsForTesting
        selectedCalendarIDs = Set(calendarsForTesting.map(\.id))
        events = eventsForTesting ?? []
        loaded = eventsForTesting != nil
        lastErrorState = errorForTesting.map(ErrorState.fixture)
    }

    /// Rich sample schedule for DEBUG-only visual capture (`-LAA_UI_TEST_TODAY_FIXTURE`).
    /// Never compiled into Release binaries.
    static func debugFixture(now: Date = Date(), calendar: Calendar = .current) -> LAATodayCalendar {
        let day = calendar.startOfDay(for: now)
        let calendars = [
            LAAGoogleCalendar(id: "work@laa-inc.com", title: "LAA Work", color: "#00585E", selected: true, writable: true),
            LAAGoogleCalendar(id: "design@laa-inc.com", title: "Atelier", color: "#6C244C", selected: true, writable: true),
            LAAGoogleCalendar(id: "personal@laa-inc.com", title: "Personal", color: "#2E6B4A", selected: true, writable: true)
        ]
        func makeEvent(_ id: String, _ title: String, dayOffset: Int, startHour: Double, durationHours: Double,
                       calendarID: String, location: String? = nil, allDay: Bool = false) -> LAACalendarEvent {
            let base = calendar.date(byAdding: .day, value: dayOffset, to: day) ?? day
            let start = allDay ? base : base.addingTimeInterval(startHour * 3600)
            let end = allDay ? (calendar.date(byAdding: .day, value: 1, to: base) ?? base.addingTimeInterval(86400))
                             : start.addingTimeInterval(durationHours * 3600)
            var event = LAACalendarEvent(id: calendarID + ":" + id, title: title, start: start, end: end,
                                         allDay: allDay, location: location)
            event.googleID = id
            event.calendarId = calendarID
            event.etag = "fixture-etag"
            return event
        }
        let samples: [LAACalendarEvent] = [
            makeEvent("allday-1", "展示会チェック", dayOffset: 0, startHour: 0, durationHours: 24,
                      calendarID: "design@laa-inc.com", location: "東京", allDay: true),
            makeEvent("ev-1", "朝会・スタンドアップ", dayOffset: 0, startHour: 10.0, durationHours: 0.75,
                      calendarID: "work@laa-inc.com", location: "オンライン"),
            makeEvent("ev-2", "Lunch", dayOffset: 0, startHour: 12.5, durationHours: 0.75,
                      calendarID: "personal@laa-inc.com"),
            makeEvent("ev-3", "Team sync", dayOffset: 0, startHour: 16.5, durationHours: 1.0,
                      calendarID: "work@laa-inc.com", location: "Studio"),
            makeEvent("ev-4", "デザインレビュー", dayOffset: 0, startHour: 17.0, durationHours: 1.0,
                      calendarID: "design@laa-inc.com"),
            makeEvent("ev-5", "スプリント計画", dayOffset: 1, startHour: 11.0, durationHours: 1.5,
                      calendarID: "work@laa-inc.com"),
            makeEvent("ev-6", "ヨガ", dayOffset: -1, startHour: 8.5, durationHours: 1.0,
                      calendarID: "personal@laa-inc.com"),
            makeEvent("ev-7", "月次レビュー", dayOffset: 2, startHour: 14.0, durationHours: 1.5,
                      calendarID: "design@laa-inc.com")
        ]
        let model = LAATodayCalendar(eventsForTesting: samples, calendarsForTesting: calendars)
        model.selectedDate = now
        if let launched = LAACalendarMode.launched {
            model.selectMode(launched)
        }
        return model
    }
    #endif
}
#endif
