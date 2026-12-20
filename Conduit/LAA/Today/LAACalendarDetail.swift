#if LAA_BUILD
import SwiftUI

struct LAACalendarDetail: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    let event: LAACalendarEvent
    let calendars: [LAAGoogleCalendar]
    let changed: () -> Void
    var onClose: (() -> Void)? = nil
    var onModalChange: ((Bool) -> Void)? = nil
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var message: String?
    @State private var series: LAACalendarEvent?
    private var hasModal: Bool { editing || confirmDelete || series != nil }
    private var writable: Bool { calendars.first(where: { $0.id == event.calendarId })?.writable == true && event.etag != nil && event.googleID != nil }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: event.title).laaTextStyle(.title).textSelection(.enabled)
                    .accessibilityIdentifier("laa.calendar.detail.title")
                Text(verbatim: whenText)
                if let location = event.location, !location.isEmpty {
                    Text(verbatim: location).textSelection(.enabled)
                    if let url = URL(string: "https://maps.apple.com/?q=" + (location.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) {
                        Link(destination: url) { Text(verbatim: "Open Map").foregroundStyle(LAAColor.link) }
                    }
                }
                if let link = event.meetingLink, let url = safeURL(link) { Link(destination: url) { Text(verbatim: "Join Meeting") } }
                if let notes = event.notes, !notes.isEmpty { Text(verbatim: notes).textSelection(.enabled) }
                ForEach(Array((event.attendees ?? []).enumerated()), id: \.offset) { _, attendee in
                    VStack(alignment: .leading) { Text(verbatim: attendee.name ?? attendee.email); Text(verbatim: attendee.email + " · " + (["accepted": "Accepted", "declined": "Declined", "tentative": "Tentative", "needsAction": "No Reply"][attendee.response ?? ""] ?? "No Reply")).laaTextStyle(.note) }
                }
                ForEach(Array((event.attachments ?? []).enumerated()), id: \.offset) { _, attachment in
                    if let url = safeURL(attachment.url) { Link(destination: url) { Text(verbatim: attachment.title) } }
                }
                if writable {
                    if event.recurringEventId != nil {
                        Text(verbatim: "この回だけを変更します").laaTextStyle(.note)
                        Button { Task { await openSeries() } } label: { Text(verbatim: "Open Series") }.disabled(busy)
                    }
                    // Actions read as actions, not as data rows; Delete carries the warning colour.
                    Button { editing = true } label: { Text(verbatim: "Edit").foregroundStyle(LAAColor.link) }.disabled(busy)
                    Button(role: .destructive) { confirmDelete = true } label: { Text(verbatim: "Delete").foregroundStyle(LAAColor.end) }.disabled(busy)
                }
                    if let message { Text(verbatim: message).foregroundStyle(LAAColor.attention) }
                }
                .listRowBackground(LAAColor.surface)
                .listRowSeparatorTint(LAAColor.separator)
            }
            .laaTextStyle(.body)
            .foregroundStyle(LAAColor.text)
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .toolbar {
                if onClose == nil {
                    LAAChromeToolbarItem(placement: .cancellationAction) {
                        LAACloseButton { dismiss() }.accessibilityIdentifier("laa.today.event.close")
                    }
                }
            }
            .sheet(isPresented: $editing) {
                LAACalendarEditor(event: event, calendars: calendars, date: event.start) {
                    changed()
                    if onClose == nil { dismiss() }
                }.environmentObject(bridge)
            }
            .sheet(item: $series) { value in LAACalendarDetail(event: value, calendars: calendars) { changed(); dismiss() }.environmentObject(bridge) }
            .confirmationDialog(Text(verbatim: event.recurrence?.isEmpty == false ? "繰り返し全体を削除しますか？" : "この予定を削除しますか？"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(role: .destructive) { Task { await remove() } } label: { Text(verbatim: "Delete") }
            } message: { Text(verbatim: "参加者にはGoogleから取消通知が届きます。") }
        }
        .onChange(of: hasModal, initial: true) { _, presented in
            onModalChange?(presented)
        }
        .onDisappear {
            onModalChange?(false)
        }
    }
    /// A timed event that ends on its start day names the day once.
    private var whenText: String {
        let format: LAADateText.Format = event.allDay ? .day : .dayTime
        let start = LAADateText.string(event.start, format)
        if !event.allDay, Calendar.current.isDate(event.start, inSameDayAs: event.end) {
            return start + " – " + LAADateText.string(event.end, .time)
        }
        return start + " – " + LAADateText.string(event.end, format)
    }
    private func safeURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.user == nil, url.password == nil else { return nil }; return url
    }
    private func openSeries() async {
        guard let id = event.recurringEventId, let calendarId = event.calendarId else { return }
        busy = true; defer { busy = false }
        do {
            let path = try LAACalendarRequest.eventPath(id: id, calendarID: calendarId)
            let response: LAABridgeResponse<LAACalendarResponse.Event> = try await bridge.request(method: "GET", path: path)
            series = try response.data.value()
        } catch { message = LAATodayCalendar.message(for: error) }
    }
    private func remove() async {
        guard let id = event.googleID, let calendarId = event.calendarId, let etag = event.etag else { return }
        busy = true; defer { busy = false }
        do {
            struct Result: Decodable { let deleted: Bool }
            let body = try JSONSerialization.data(withJSONObject: ["calendarId": calendarId, "etag": etag])
            let _: LAABridgeResponse<Result> = try await bridge.request(method: "DELETE", path: try LAACalendarRequest.eventPath(id: id), jsonBody: body, idempotencyKey: LAABridgeIdempotencyKey())
            changed()
            if let onClose { onClose() } else { dismiss() }
        } catch { message = LAATodayCalendar.message(for: error) }
    }
}
#endif
