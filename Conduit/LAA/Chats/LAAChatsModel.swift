#if LAA_BUILD
import Foundation

struct LAAChatsPerson: Identifiable, Equatable {
    let profile: String
    let name: String
    let role: String
    let available: Bool
    var lastMessage: String? = nil
    var lastMessageAt: Date? = nil
    var id: String { profile }

    var staff: LAAStaff? { LAAStaff(profile: profile) }
    /// Where the list puts this person; nil for a profile LAA does not know.
    var placement: LAAStaff.Placement? { staff?.placement }
}

/// A row's preview in the list: the latest live row, else the latest cached
/// one, else the roster's `last_session.preview`. A reply that is only
/// Hermes' no-reply token ([SILENT]) leaves no message for the reader, so the
/// list skips it here and keeps the row before it. Records are not changed.
enum LAAChatsPreview {
    /// Protocol text, not localized: what a turn answers when it sends nothing.
    static let noReplySentinel = "[SILENT]"

    struct Choice: Equatable {
        let text: String
        let timestamp: String?
    }

    /// The whole text is the token, outer whitespace aside; case counts.
    static func isNoReplySentinel(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines) == noReplySentinel
    }

    /// Someone's words: a user or assistant row with text, except internal
    /// Session/Bridge envelopes, tagged internal rows, or an assistant row
    /// that is only the `[SILENT]` token. A person's own "[SILENT]" stays.
    static func shows(role: MessageRole, content: String, displayKind: String? = nil, audience: String? = nil) -> Bool {
        guard role == .user || role == .assistant, !content.isEmpty else { return false }
        guard !isInternalNotice(content) else { return false }
        guard !LAAChatVisibility.isInternalText(content, displayKind: displayKind, audience: audience) else { return false }
        return !(role == .assistant && isNoReplySentinel(content))
    }

    /// Hermes' own notices ("[System: The active model … has changed …]" and
    /// the other `[System: …]` lines) are not someone's words (BUS-558).
    static func isInternalNotice(_ text: String) -> Bool {
        MessageNormalizer.modelChangeActivity(fromText: text) != nil
            || MessageNormalizer.systemNoticeText(fromText: text) != nil
    }

    static func latest(_ messages: [ChatMessage]) -> ChatMessage? {
        messages.last { shows(role: $0.role, content: $0.content, displayKind: $0.displayKind, audience: $0.audience) }
    }

    static func latest(_ messages: [OfflineCachedMessage]) -> OfflineCachedMessage? {
        messages.last { shows(role: $0.role, content: $0.content, displayKind: $0.displayKind, audience: $0.audience) }
    }

    /// For the `定期実行` group, routine report cards (`role == .system`,
    /// `[Cron job "…" report: …]`) are the main content; include them alongside
    /// normal turns so the Chat list shows the latest scheduled run.
    static func showsInRoutines(role: MessageRole, content: String, displayKind: String? = nil, audience: String? = nil) -> Bool {
        if role == .system, MessageNormalizer.isCronReportNote(content) { return true }
        return shows(role: role, content: content, displayKind: displayKind, audience: audience)
    }

    static func latestInRoutines(_ messages: [ChatMessage]) -> ChatMessage? {
        messages.last { showsInRoutines(role: $0.role, content: $0.content, displayKind: $0.displayKind, audience: $0.audience) }
    }

    static func latestInRoutines(_ messages: [OfflineCachedMessage]) -> OfflineCachedMessage? {
        messages.last { showsInRoutines(role: $0.role, content: $0.content, displayKind: $0.displayKind, audience: $0.audience) }
    }

    /// One row's line of someone's words: the user's own text of a quoted
    /// reply, with links and files read as the transcript names them.
    static func excerpt(_ text: String) -> String {
        ChatQuote.excerpt(of: LAAChatsPreviewText.readable(ReplyQuoteEnvelope.parse(text)?.message ?? text))
    }

    /// Formats a group's preview line: routine reports show `<Staff> · <Title>`,
    /// and group replies prefix the speaking staff member when known.
    static func groupExcerpt(role: MessageRole, text: String, speaker: String?) -> String {
        if let report = MessageNormalizer.cronReport(text) {
            let cleaned = LAARoutineDisplayName.clean(report.title)
            if let staff = LAASender.reportStaff(speaker: speaker, title: report.title) {
                let name = LAAChatPerson.name(staff.name)
                return name.isEmpty || cleaned.hasPrefix(name) ? cleaned : "\(name) · \(cleaned)"
            }
            return cleaned
        }
        let body = excerpt(text)
        guard role == .assistant, let speaker = LAASenderRun.groupSpeaker(speaker),
              let staff = LAAStaff(profile: speaker) else { return body }
        let name = LAAChatPerson.name(staff.name)
        return name.isEmpty ? body : "\(name): \(body)"
    }

    /// The roster preview carries no role: exact `[SILENT]` tokens and internal
    /// envelopes are left out.
    static func choose(live: ChatMessage?, cached: OfflineCachedMessage?, roster: String?) -> Choice? {
        if let live, shows(role: live.role, content: live.content, displayKind: live.displayKind, audience: live.audience) {
            return Choice(text: live.content, timestamp: live.timestamp)
        }
        if let cached, shows(role: cached.role, content: cached.content, displayKind: cached.displayKind, audience: cached.audience) {
            return Choice(text: cached.content, timestamp: cached.timestamp)
        }
        guard let roster,
              !isNoReplySentinel(roster),
              !isInternalNotice(roster),
              !LAAChatVisibility.isInternalText(roster, displayKind: nil, audience: nil) else { return nil }
        // A cron report never shows its internal header line.
        return Choice(text: MessageNormalizer.cronReport(roster)?.body ?? roster, timestamp: nil)
    }
}

/// The Chat list's sections, in order: the groups, then one staff list
/// (Monet, the roster staff, the uncensored Monet last).
enum LAAChatsPlacement {
    static func monet(_ people: [LAAChatsPerson]) -> LAAChatsPerson? {
        people.first { $0.staff == .monet }
    }

    /// Monet（無検閲） sits last regardless of host order (Dots retired from Hortensia, 2026-12-14).
    static func monetVariants(_ people: [LAAChatsPerson]) -> [LAAChatsPerson] {
        [LAAStaff.monetUncensored].compactMap { variant in
            people.first { $0.staff == variant }
        }
    }

    static func people(_ people: [LAAChatsPerson], in placement: LAAStaff.Placement) -> [LAAChatsPerson] {
        people.filter { $0.staff != .monet && $0.placement == placement }
    }

    /// The one staff list (owner, 2026-12-07): Monet first, seated employees, then uncensored Monet last.
    /// Backend-only profiles such as laa-soap stay out of Hortensia Chat.
    static func staff(_ people: [LAAChatsPerson]) -> [LAAChatsPerson] {
        [monet(people)].compactMap { $0 }
            + Self.people(people, in: .employee)
            + monetVariants(people)
    }
}

/// A group's row in the Chat list: the group, its latest words and unread
/// count when this device knows them.
struct LAAChatsGroupRow: Identifiable, Equatable {
    let group: LAAGroup
    var lastMessage: String? = nil
    var lastMessageAt: Date? = nil
    var unread: Int = 0
    var id: String { group.id }

    /// All Staff and 定期実行 read their fixed names; the owner's own groups
    /// read theirs.
    var name: String {
        switch group.kind {
        case .allStaff: return LAACopy.Groups.allStaff
        case .routines: return LAACopy.Groups.routines
        case .custom: return group.name
        }
    }
}

enum LAAChatsLoadState: Equatable {
    case loading, ready, offline, unsupported
    case failed(String)
}

/// Row identifiers shared by the Mac Chat list's selection, hover and keyboard
/// focus tracking so every section (Monet, variants, employees, groups) speaks
/// the same keys.
enum LAAChatsRowID {
    static func person(_ profile: String) -> String { "person.\(profile)" }
    static func group(_ groupID: String) -> String { "group.\(groupID)" }
    static func room(_ roomID: String) -> String { "room.\(roomID)" }
}

/// The Mac's list column: which row stays highlighted, and the keyboard
/// requests the menu bar sends it. The phone passes none of this.
struct LAAChatsListSelection: Equatable {
    var profile: String? = nil
    var roomID: String? = nil
    /// The LAA group whose conversation is open (it is one of Monet's).
    var groupID: String? = nil
    var focusSearch = 0
    var reload = 0
    var newChat = 0

    var isEmpty: Bool { profile == nil && roomID == nil && groupID == nil }

    /// Whether `rowID` identifies the currently open detail.
    func matches(rowID: String) -> Bool {
        if rowID.hasPrefix("person.") {
            return roomID == nil && groupID == nil && profile == String(rowID.dropFirst("person.".count))
        }
        if rowID.hasPrefix("group.") {
            return roomID == nil && groupID == String(rowID.dropFirst("group.".count))
        }
        if rowID.hasPrefix("room.") {
            return roomID == String(rowID.dropFirst("room.".count))
        }
        return false
    }
}

/// Mac Chat list arrow-key navigation, search toggle, and Escape rules:
/// step from the focused row, or from the currently selected row before
/// keyboard focus has landed on one, clamping at both ends; clear stale focus
/// when filtering removes a row; clear search text whenever search hides; and
/// handle Escape in layers (dismiss search first, then close open chat).
enum LAAChatsListNavigation {
    enum EscapeAction: Equatable {
        case dismissSearch
        case closeConversation
        case none
    }

    static func nextFocus(current: String?, selected: String?, in rowIDs: [String], delta: Int) -> String? {
        guard !rowIDs.isEmpty else { return nil }
        if let anchor = current ?? selected, let index = rowIDs.firstIndex(of: anchor) {
            return rowIDs[min(max(index + delta, 0), rowIDs.count - 1)]
        }
        return delta > 0 ? rowIDs.first : rowIDs.last
    }

    /// Drops a keyboard focus ID that is no longer present in the visible rows.
    static func reconciledFocus(current: String?, in rowIDs: [String]) -> String? {
        guard let current, rowIDs.contains(current) else { return nil }
        return current
    }

    /// Resolves which row `Return` opens: explicit keyboard focus first, then
    /// the selected row, or the first visible match while actively searching.
    static func targetToOpen(focused: String?, selected: String?, in rowIDs: [String], searching: Bool) -> String? {
        if let focused, rowIDs.contains(focused) { return focused }
        if let selected, rowIDs.contains(selected) { return selected }
        return searching ? rowIDs.first : nil
    }

    /// Toggling the Mac Chat search field closed always clears `query` so a
    /// hidden filter can never strand rows with no visible search bar.
    static func toggledSearch(showSearch: Bool, query: String) -> (showSearch: Bool, query: String) {
        showSearch ? (false, "") : (true, query)
    }

    /// Layered Mac Escape: close an open/non-empty search first, else close
    /// the open conversation, else ignore so sheets/system handlers run.
    static func escapeAction(showSearch: Bool, query: String, hasOpenConversation: Bool) -> EscapeAction {
        if showSearch || !query.isEmpty { return .dismissSearch }
        return hasOpenConversation ? .closeConversation : .none
    }
}

struct LAAChatsSnapshot: Equatable {
    var people: [LAAChatsPerson]
    /// Legacy hosted rooms. The list no longer shows them (owner, 2026-11-29).
    var rooms: [GroupRoom]
    /// The connection and the LAA group listing's read, for the notes.
    var groupsState: LAAChatsLoadState
    var canCreateChat: Bool
    var canCreateGroup: Bool
    /// Unread messages per profile, when the loaded list can count them.
    var unreadByProfile: [String: Int] = [:]
    /// The LAA groups in the listing's order (All Staff, 定期実行, the owner's).
    var groups: [LAAChatsGroupRow] = []
    /// The active profile's scheduled jobs and its recent cron runs.
    var cronJobs: [CronJob] = []
    var cronRuns: [SessionSummary] = []
    var cronZoneLabel: String? = nil
    /// Whether `cronJobs` was read. An unread or failed read is not "none".
    var cronState: LAAChatsLoadState = .ready
    /// Rows Hermes sent that this app could not read: the list is partial.
    var cronSkipped: Int = 0
    /// The profile whose Hermes connection produced these jobs; a job that
    /// runs in its own conversation belongs to it.
    var cronProfile: String = ""

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.people == rhs.people
            && lhs.rooms == rhs.rooms
            && lhs.groupsState == rhs.groupsState
            && lhs.canCreateChat == rhs.canCreateChat
            && lhs.canCreateGroup == rhs.canCreateGroup
            && lhs.unreadByProfile == rhs.unreadByProfile
            && lhs.groups == rhs.groups
            && lhs.cronRuns == rhs.cronRuns
            && lhs.cronZoneLabel == rhs.cronZoneLabel
            && lhs.cronState == rhs.cronState
            && lhs.cronSkipped == rhs.cronSkipped
            && lhs.cronProfile == rhs.cronProfile
            && lhs.cronJobs.map(\.id) == rhs.cronJobs.map(\.id)
    }
}

/// What the Chats list says about scheduled jobs. Readiness and failure stay
/// apart from an empty list, and an unread list is never "stopped".
enum LAAChatsCron {
    static func loadState(_ phase: CronJobsPhase, connected: Bool) -> LAAChatsLoadState {
        switch phase {
        case .ready: return .ready
        case .failed: return .failed(LAACopy.chatsCronUnavailable)
        case .loading, .idle: return connected ? .loading : .offline
        }
    }
}

/// Search only what the existing Hermes catalogs have actually returned.
enum LAAChatsSearch {
    static func matches(_ query: String, _ values: [String?]) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return values.compactMap { $0 }.contains {
            $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    static func person(_ person: LAAChatsPerson, matches query: String) -> Bool {
        matches(query, [person.name, person.role, person.profile])
    }

    static func group(_ row: LAAChatsGroupRow, matches query: String) -> Bool {
        matches(query, [row.name, row.group.name] + row.group.memberStaff.map(\.name))
    }

    static func room(_ room: GroupRoom, matches query: String) -> Bool {
        matches(query, [room.name] + room.members.flatMap { [$0.displayName, $0.profile, $0.handle] })
    }

    /// Groups are the only source that loads; an empty search waits for it.
    static func emptySearchState(groups: LAAChatsLoadState) -> LAAChatsLoadState {
        switch groups {
        case .failed, .unsupported: return .failed("")
        default: return groups
        }
    }
}
#endif
