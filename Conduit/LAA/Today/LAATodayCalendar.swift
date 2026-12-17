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

        func value(calendar inputCalendar: Calendar = .current) throws -> LAACalendarEvent {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = inputCalendar.timeZone
            func date(_ text: String) -> Date? {
                if allDay {
                    guard text.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
                    let parts = text.split(separator: "-").compactMap { Int($0) }
                    guard parts.count == 3 else { return nil }
                    let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
                    guard let value = calendar.date(from: components),
                          calendar.component(.year, from: value) == parts[0],
                          calendar.component(.month, from: value) == parts[1],
                          calendar.component(.day, from: value) == parts[2] else { return nil }
                    return value
                }
                let formatter = ISO8601DateFormatter()
                if let value = formatter.date(from: text) { return value }
                formatter.formatOptions.insert(.withFractionalSeconds)
                return formatter.date(from: text)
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

@MainActor final class LAATodayCalendar: ObservableObject {
    @Published private(set) var events: [LAACalendarEvent] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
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
    private var cacheKey: String?
    private var calendarsFetchedAt: Date?
    private var calendarsFetchedRevision: Int?
    private var generation = 0
    private var currentDay = Calendar.current.startOfDay(for: Date())
    // LAA personal copy is rendered with Text(verbatim:).
    private static let connectMessage = "Disconnected"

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
        let formatter = ISO8601DateFormatter()
        var parts = URLComponents()
        parts.path = "/v1/calendar/events"
        parts.queryItems = [URLQueryItem(name: "start", value: formatter.string(from: start)),
                           URLQueryItem(name: "end", value: formatter.string(from: end))]
        return parts.string ?? "/v1/calendar/events"
    }

    func toggleCalendarSelection(_ id: String) {
        if selectedCalendarIDs.contains(id) {
            selectedCalendarIDs.remove(id)
        } else {
            selectedCalendarIDs.insert(id)
        }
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

    func refresh(bridge: LAABridgeSession, forceCalendars: Bool = false, now: Date = Date()) async {
        guard bridge.status == .paired, let deviceID = bridge.deviceID else {
            cacheKey = nil; calendars = []; selectedCalendarIDs = []
            calendarsFetchedAt = nil; calendarsFetchedRevision = nil
            await refresh(isPaired: false) { LAACalendarResponse(items: []) }; return
        }
        let identity = deviceID + ":calendar"
        if cacheKey != identity {
            cacheKey = identity
            calendarsFetchedAt = nil
            calendarsFetchedRevision = nil
            let cached = LAAGoogleCache.read(LAACalendarLocalState.self, key: identity)
            calendars = cached?.calendars ?? []; selectedCalendarIDs = Set(cached?.selectedIDs ?? [])
            events = cached?.events ?? []; skippedCount = cached?.skippedCount ?? 0; loaded = cached != nil
        }
        isLoading = true; errorMessage = nil
        generation += 1; let current = generation
        defer { if current == generation { isLoading = false } }
        do {
            if Self.shouldFetchCalendars(
                hasCalendars: !calendars.isEmpty,
                fetchedAt: calendarsFetchedAt,
                fetchedRevision: calendarsFetchedRevision,
                bridgeRevision: bridge.revision,
                force: forceCalendars,
                now: now
            ) {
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
                events = []; skippedCount = 0; loaded = true; saveLocal()
                LAACalendarSnapshot.save(nil)
                WidgetCenter.shared.reloadTimelines(ofKind: "LAANextEvent")
                return
            }
            let range = mode.fetchRange(containing: selectedDate)
            var parts = URLComponents(); parts.path = "/v1/calendar/events"
            let iso = ISO8601DateFormatter()
            parts.queryItems = [URLQueryItem(name: "start", value: iso.string(from: range.start)), URLQueryItem(name: "end", value: iso.string(from: range.end))]
                + selectedCalendarIDs.sorted().map { URLQueryItem(name: "calendarId", value: $0) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let requestPath = parts.string else { throw LAABridgeError.invalidAddress }
            let response: LAABridgeResponse<LAACalendarResponse> = try await bridge.request(method: "GET", path: requestPath, timeout: 30)
            let values = try response.data.items.map { try $0.value() }.sorted { $0.start < $1.start }
            guard current == generation, !Task.isCancelled else { return }
            events = values; skippedCount = response.data.skippedCount ?? 0; loaded = true; saveLocal()
            // Only publish a next-event snapshot when this range contains now (avoid Foundation Date >=).
            if !(now < range.start) && range.end > now {
                LAACalendarSnapshot.save(.init(updatedAt: now, events: values))
                WidgetCenter.shared.reloadTimelines(ofKind: "LAANextEvent")
            }
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            errorMessage = Self.message(for: error)
        }
    }

    private func saveLocal() {
        guard let cacheKey else { return }
        LAAGoogleCache.save(LAACalendarLocalState(calendars: calendars, selectedIDs: Array(selectedCalendarIDs), events: events, skippedCount: skippedCount), key: cacheKey)
    }

    func refresh(isPaired: Bool, now: Date = Date(), load: () async throws -> LAACalendarResponse) async {
        generation += 1
        let current = generation
        errorMessage = nil
        guard isPaired else {
            events = []; skippedCount = 0; loaded = false
            LAACalendarSnapshot.save(nil)
            WidgetCenter.shared.reloadTimelines(ofKind: "LAANextEvent")
            isLoading = false
            errorMessage = Self.connectMessage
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
            errorMessage = Self.message(for: error)
        }
    }

    static func message(for error: Error) -> String {
        if let error = error as? LAABridgeHTTPError {
            switch error.code {
            case "calendar_not_configured": return "Googleカレンダーは未連携です"
            case "calendar_auth_required": return "Googleカレンダーの再認証が必要です"
            case "calendar_access_denied": return "カレンダーの読み取り権限がありません"
            case "calendar_unavailable": return "Googleカレンダーに接続できません"
            case "calendar_not_found": return "予定が見つかりません"
            case "calendar_conflict": return "予定が別の場所で変更されました"
            case "calendar_too_many_events": return "予定が多すぎます。表示するカレンダーを減らしてください。"
            case "calendar_invalid_response": return "カレンダーの応答を読み取れません"
            default:
                if error.status == 401 { return "Macへの再接続が必要です" }
                if error.status == 403 { return "この端末にはカレンダーの権限がありません" }
                if error.status == 404 { return "Macのカレンダー連携の更新が必要です" }
            }
        }
        if let error = error as? LAABridgeError, error == .unauthorized || error == .revoked {
            return "Macへの再接続が必要です"
        }
        return "予定を読み取れませんでした。再試行してください。"
    }

    #if DEBUG
    init(eventsForTesting: [LAACalendarEvent]? = nil, errorForTesting: String? = nil, calendarsForTesting: [LAAGoogleCalendar] = []) {
        calendars = calendarsForTesting
        selectedCalendarIDs = Set(calendarsForTesting.map(\.id))
        events = eventsForTesting ?? []
        loaded = eventsForTesting != nil
        errorMessage = errorForTesting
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
