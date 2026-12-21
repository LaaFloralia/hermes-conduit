#if LAA_BUILD
import SwiftUI

struct LAACalendarEditor: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    let event: LAACalendarEvent?
    let calendars: [LAAGoogleCalendar]
    let saved: () -> Void
    @State private var title: String
    @State private var calendarId: String
    @State private var start: Date
    @State private var end: Date
    @State private var allDay: Bool
    @State private var location: String
    @State private var notes: String
    @State private var attendees: String
    @State private var recurrence: String
    @State private var reminder: Int = -1
    @State private var busy = false
    @State private var uncertain = false
    @State private var message: String?
    @State private var confirmSave = false
    @State private var key = LAABridgeIdempotencyKey()
    init(event: LAACalendarEvent?, calendars: [LAAGoogleCalendar], date: Date, saved: @escaping () -> Void) {
        self.event = event; self.calendars = calendars; self.saved = saved
        _title = State(initialValue: event?.title ?? "")
        _calendarId = State(initialValue: event?.calendarId ?? calendars.first(where: \.writable)?.id ?? "primary")
        _start = State(initialValue: event?.start ?? date)
        _end = State(initialValue: event?.end ?? date.addingTimeInterval(3600))
        _allDay = State(initialValue: event?.allDay ?? false)
        _location = State(initialValue: event?.location ?? "")
        _notes = State(initialValue: event?.notes ?? "")
        _attendees = State(initialValue: event?.attendees?.map(\.email).joined(separator: ", ") ?? "")
        _recurrence = State(initialValue: event?.recurrence?.joined(separator: "\n") ?? "")
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $title) { Text(verbatim: "Title") }
                        .laaInputTextFont()
                    Picker(selection: $calendarId) {
                        ForEach(calendars.filter(\.writable)) { item in Text(verbatim: item.title).tag(item.id) }
                    } label: { Text(verbatim: "Calendar") }.disabled(event != nil)
                    Toggle(isOn: $allDay) { Text(verbatim: "All Day") }
                        .toggleStyle(.laaLiquidGlass)
                    DatePicker(selection: $start, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute]) { Text(verbatim: "Start") }
                    DatePicker(selection: $end, in: start..., displayedComponents: allDay ? [.date] : [.date, .hourAndMinute]) { Text(verbatim: "End") }
                    TextField(text: $location) { Text(verbatim: "Location") }
                        .laaInputTextFont()
                    TextField(text: $attendees, axis: .vertical) { Text(verbatim: "Attendees") }
                        .laaInputTextFont()
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(text: $notes, axis: .vertical) { Text(verbatim: "Notes") }.laaInputTextFont().lineLimit(4...12)
                }
                if event?.recurringEventId == nil {
                    Section {
                        Menu {
                            Button { recurrence = "" } label: { Text(verbatim: "Never") }
                            Button { recurrence = "RRULE:FREQ=DAILY" } label: { Text(verbatim: "Daily") }
                            Button { recurrence = "RRULE:FREQ=WEEKLY" } label: { Text(verbatim: "Weekly") }
                            Button { recurrence = "RRULE:FREQ=MONTHLY" } label: { Text(verbatim: "Monthly") }
                            Button { recurrence = "RRULE:FREQ=YEARLY" } label: { Text(verbatim: "Yearly") }
                        } label: { Text(verbatim: recurrenceTitle) }
                    } header: { Text(verbatim: "Repeat") }
                }
                Picker(selection: $reminder) {
                    Text(verbatim: "Default").tag(-1)
                    Text(verbatim: "At Start").tag(0)
                    Text(verbatim: "10m Before").tag(10)
                    Text(verbatim: "30m Before").tag(30)
                    Text(verbatim: "1d Before").tag(1440)
                } label: { Text(verbatim: "Alert") }
                if let message { Text(verbatim: message).foregroundStyle(LAAColor.attention) }
            }
            .laaTextStyle(.body)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(Text(verbatim: event == nil ? "Create Event" : "Edit Event"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Text(verbatim: LAACopy.cancel) }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button { confirmSave = true } label: { Text(verbatim: LAACopy.save) }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(start < end) || busy || uncertain)
                }
            }
            .confirmationDialog(Text(verbatim: "Googleカレンダーに保存しますか？"), isPresented: $confirmSave, titleVisibility: .visible) {
                Button { Task { await save() } } label: { Text(verbatim: LAACopy.save) }
            } message: { Text(verbatim: "参加者がいる場合は、Googleから予定の通知が送られます。") }
        }.interactiveDismissDisabled(busy)
            .onChange(of: allDay) { _, value in
                if value {
                    let range = LAACalendarDates.allDayRange(start: start, end: end)
                    start = range.start; end = range.end
                }
            }
            .onChange(of: start) { _, value in
                if allDay && !(value < end) {
                    let startOfDay = Calendar.current.startOfDay(for: value)
                    end = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay.addingTimeInterval(86_400)
                }
            }
    }
    private var recurrenceTitle: String {
        ["": "Never", "RRULE:FREQ=DAILY": "Daily", "RRULE:FREQ=WEEKLY": "Weekly",
         "RRULE:FREQ=MONTHLY": "Monthly", "RRULE:FREQ=YEARLY": "Yearly"][recurrence] ?? "Custom"
    }
    private func save() async {
        busy = true; defer { busy = false }
        do {
            let iso = ISO8601DateFormatter()
            let formatter = DateFormatter(); formatter.calendar = Calendar(identifier: .gregorian); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
            var body: [String: Any] = ["calendarId": calendarId, "title": title, "allDay": allDay,
                "start": allDay ? formatter.string(from: start) : iso.string(from: start), "end": allDay ? formatter.string(from: end) : iso.string(from: end),
                "timeZone": event?.timeZone ?? TimeZone.current.identifier, "location": location, "description": notes,
                "attendees": attendees.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" }).map { ["email": $0.trimmingCharacters(in: .whitespacesAndNewlines)] }]
            if event?.recurringEventId == nil { body["recurrence"] = recurrence.split(separator: "\n").map(String.init) }
            // Existing reminders stay unchanged until the user changes this control.
            if event == nil || reminder != -1 { body["reminderMinutes"] = reminder < 0 ? NSNull() : reminder as Any }
            if let etag = event?.etag { body["etag"] = etag }
            let path = try event?.googleID.map { try LAACalendarRequest.eventPath(id: $0) } ?? "/v1/calendar/events"
            let _: LAABridgeResponse<LAACalendarResponse.Event> = try await bridge.request(method: event == nil ? "POST" : "PATCH", path: path,
                jsonBody: JSONSerialization.data(withJSONObject: body), idempotencyKey: key)
            saved(); dismiss()
        } catch {
            if let http = error as? LAABridgeHTTPError, http.status < 500 {
                key = LAABridgeIdempotencyKey()
                message = http.code == "calendar_conflict" ? "別の場所で変更されています。閉じて再読み込みしてください。" : "保存できませんでした。入力と権限を確認してください。"
            } else {
                uncertain = true
                message = "保存結果を確認できません。重複を避けるため、閉じて予定を再読み込みしてください。"
            }
        }
    }
}
#endif
